# frozen_string_literal: true

require 'rails_helper'

# What:  inviting an address into a conversation from the form that starts one, as a guest
#        of the organisation (Conversations::GuestInvitation inside
#        Actors::StartConversation), the status line of a conversation that waits for an
#        invitation, and "Erneut einladen" (Organisations::ConversationInvitationsController,
#        Actors::ResendConversationInvitation).
# Why:   an invitation makes a membership. So only a person whose own role takes a seat
#        invites (a guest never does), the guest takes no seat, the answer on screen is the
#        same whatever account an address may belong to (the form must not tell whether a
#        hidden login address exists), and a conversation answers 404, never 403. An
#        address gets one redeemable invitation per organisation, sent again when it is
#        reused, and an expired one is not taken again.
# How:   requests through the controllers, the rows counted before and after, the mails
#        read from the test queue.
RSpec.describe 'Inviting an address into a conversation', :ci_guard, :conversations_on, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:other_organisation) { create(:organisation, name: 'Süd GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:guest_role) { in_org { Role.guest_for(organisation) } }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch') } }
  let(:other_project) { in_org { create(:project, organisation: organisation, name: 'Intern') } }

  # Ben invites: his role takes a seat. Ada is an admin, Cleo a member Ben may not see,
  # Gina a guest.
  let(:ben) { person('Ben', 'Leser', member_role, projects: [project]) }
  let(:ada) { person('Ada', 'Autorin', admin_role) }
  let(:cleo) { person('Cleo', 'Verborgen', member_role, projects: [other_project]) }
  let(:gina) { person('Gina', 'Gast', guest_role) }
  let(:address) { 'gast.neu@example.com' }

  around { |example| with_test_queue_adapter { example.run } }

  before { allow(Conversations::LiveSignal).to receive(:call) }

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role, projects: [], organisation: self.organisation)
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      projects.each do |each_project|
        create(:project_permission, user: user, project: each_project, tickets_access: 'read_write')
      end
    end
    user
  end

  def page = Nokogiri::HTML(response.body)

  # The end of a period as a page of the conversations words it: in the zone of the person
  # who reads (ReaderTimeZone), not in the zone of the application.
  def period_end(time, reader: ben) = I18n.l(time.in_time_zone(reader.time_zone), format: :short)

  # The addresses of the chips a form holds (the template of a new chip left out).
  def chips_in(node) = node.css('[data-conversation-invite-target="chips"] [data-conversation-invite-chip] input').pluck('value')

  def start(recipient_ids: [], invite_emails: [address], body: 'Hallo, hier die Unterlagen.', **extra)
    post organisation_conversations_path(organisation),
         params: { conversation: { recipient_ids: recipient_ids, invite_emails: invite_emails, body: body }, **extra }
  end

  def started = in_org { Conversation.where(creator_id: ben.id).order(:created_at).last }
  def invitations_of(email) = in_org { Invitation.where(email: email).order(:created_at).to_a }
  def links_of(conversation) = in_org { ConversationInvitation.where(conversation_id: conversation.id).pluck(:invitation_id) }
  def participants_of(conversation) = in_org { ConversationParticipant.where(conversation_id: conversation.id).pluck(:user_id) }

  def counts
    in_org do
      { conversations: Conversation.count, invitations: Invitation.count, links: ConversationInvitation.count,
        memberships: Membership.unscoped.count, seat_events: SeatEvent.count }
    end
  end

  # The invitation mails on the queue, as the params they were sent with. Reading them
  # loads each record of a mail by its id, one at a time: a read of the spec, not of the
  # application, so Prosopite does not count it.
  def invitation_mails
    Prosopite.pause do
      ActiveJob::Base.queue_adapter.enqueued_jobs.select { |job| job[:job] <= ActionMailer::MailDeliveryJob }
                     .map { |job| ActiveJob::Arguments.deserialize(job[:args]) }
                     .select { |arguments| arguments[0..1] == %w[InvitationMailer invite_email] }
                     .map { |arguments| arguments.last[:params] }
    end
  end

  # A conversation of Ben's (or of `by`) that waits for an invitation into it, sent `sent_at`.
  def waiting_conversation(sent_at:, with: [], email: address, by: ben)
    in_org do
      conversation = create(:conversation, organisation: organisation, creator: by)
      ([by] + with).each { |user| create(:conversation_participant, conversation: conversation, user: user) }
      create(:conversation_post, conversation: conversation, user: by, body: 'Vor der Einladung.')
      invitation = create(:invitation, organisation: organisation, email: email, inviter: by, conversation_only: true,
                                       role: guest_role, sent_at: sent_at)
      create(:conversation_invitation, conversation: conversation, invitation: invitation, added_by: by)
      [conversation, invitation]
    end
  end

  # The person who has the address accepts through the sign-up form with the token.
  def accept_by_sign_up(invitation)
    sign_out :user
    post user_registration_path, params: {
      token: invitation.token,
      user: { first_name: 'Klara', last_name: 'Kundin', password: 'securePassword1!',
              password_confirmation: 'securePassword1!', terms_accepted: '1' }
    }.merge(bot_trap_params)
    User.find_by!(email: invitation.normalized_email)
  end

  describe 'starting a conversation with an address' do
    before { sign_in ben }

    it 'invites the address as a guest without projects, links the invitation and writes the first message' do
      freeze_time do
        start(invite_emails: [" Gast.Neu@Example.com\t"])

        conversation = started
        expect(response).to redirect_to(organisation_conversation_path(organisation, conversation))
        invitation = invitations_of(address).sole
        expect(invitation).to have_attributes(conversation_only: true, role_id: guest_role.id, inviter_id: ben.id,
                                              sent_at: Time.current, accepted_at: nil, locale: 'de')
        expect(links_of(conversation)).to eq([invitation.id])
        expect(participants_of(conversation)).to eq([ben.id])
        bodies = in_org { conversation.conversation_posts.map(&:plain_text_version) }
        expect(bodies).to eq(['Hallo, hier die Unterlagen.'])
      end
    end

    it 'takes no seat and writes no membership, and sends one mail naming Ben' do
      before = counts

      start
      expect(invitation_mails).to eq([{ invitation: invitations_of(address).sole, inviter: ben }])

      expect(counts).to eq(before.merge(conversations: before[:conversations] + 1, invitations: before[:invitations] + 1,
                                        links: before[:links] + 1))
    end

    it 'goes to people and addresses together' do
      start(recipient_ids: [ada.id], invite_emails: [address, 'zweite@example.com'])

      expect(participants_of(started)).to contain_exactly(ben.id, ada.id)
      expect(links_of(started).size).to eq(2)
      expect(invitation_mails.size).to eq(2)
    end

    # The form must not tell whether an account has an address: a member Ben may not see,
    # an account outside the organisation and nobody are answered alike, and nobody joins
    # before accepting.
    it 'answers alike for the address of a hidden member, of an account elsewhere and of nobody' do
      outside = create(:user, email: 'konto.woanders@example.com')
      # Three requests of one kind: what repeats is the request, not a read per row. At one
      # moment, because the line names the minute its period ends.
      answers = freeze_time do
        Prosopite.pause do
          [cleo.email, outside.email, 'niemand@example.com'].map do |email|
            start(invite_emails: [email])
            # Started at one moment: the conversation is the one the answer names.
            conversation = in_org { Conversation.find(response.location[%r{/conversations/([^/?]+)}, 1]) }
            location = response.location.sub(conversation.id, ':id')
            get organisation_conversation_path(organisation, conversation)
            line = page.at_css('[data-conversation-waiting] li').text.squish.sub(email, ':address')
            expect(participants_of(conversation)).to eq([ben.id])
            expect(invitations_of(email).size).to eq(1)
            [location, line]
          end
        end
      end

      expect(answers.uniq.size).to eq(1)
      expect(in_org { Membership.find_by(user: cleo, organisation: organisation).role_id }).to eq(member_role.id)
    end

    # The address holds a link that works: another mail would say nothing new, and a
    # member who starts conversation after conversation with one address would send it
    # a mail each time. Its period starts again here, and nowhere else.
    it 'reuses the invitation an address can still accept here: linked, not sent again, one acceptance for both' do
      earlier, invitation = waiting_conversation(sent_at: 2.days.ago)
      sent_earlier = in_org { ConversationInvitation.find_by!(conversation: earlier).sent_at }

      freeze_time do
        start(invite_emails: [address.upcase])
        # The moment is frozen to the second, before the earlier conversation was made.
        later = in_org { Conversation.where(creator: ben).where.not(id: earlier.id).sole }

        expect(invitations_of(address)).to eq([invitation])
        expect(links_of(later)).to eq([invitation.id])
        expect(links_of(earlier)).to eq([invitation.id])
        expect(invitation.reload.sent_at).to eq(Time.current)
        expect(in_org { ConversationInvitation.where(invitation: invitation).to_h { |row| [row.conversation_id, row.sent_at] } })
          .to eq(earlier.id => sent_earlier, later.id => Time.current)
      end
      expect(invitation_mails).to be_empty
    end

    # The period of an invitation runs per conversation: the line of a new one says what a
    # new invitation would say, and tells the writer nothing of a conversation that
    # invited the address before.
    it 'starts the period of an invitation the address already had again with this conversation' do
      waiting_conversation(sent_at: 30.hours.ago, by: ada)

      freeze_time do
        start
        get organisation_conversation_path(organisation, started)

        expect(page.at_css('[data-conversation-waiting] li').text.squish)
          .to eq(I18n.t('views.organisations.conversations.invitations.waiting',
                        address: address, until: period_end(Invitation::VALIDITY.from_now)))
      end
    end

    # A pending invitation's role can be changed on the members page; the chip and the
    # mail of a conversation say "as a guest".
    it 'takes no invitation whose role was changed on the members page' do
      _earlier, changed = waiting_conversation(sent_at: 1.hour.ago)
      in_org { changed.update!(role: member_role) }

      start

      fresh = invitations_of(address) - [changed]
      expect(fresh.map(&:role_id)).to eq([guest_role.id])
      expect(links_of(started)).to eq([fresh.first.id])
    end

    it 'takes no expired invitation again: the address gets a new one' do
      _earlier, expired = waiting_conversation(sent_at: (Invitation::VALIDITY + 1.hour).ago)

      start

      fresh = invitations_of(address) - [expired]
      expect(fresh.size).to eq(1)
      expect(links_of(started)).to eq([fresh.first.id])
      expect(expired.reload.sent_at).to be < Invitation::VALIDITY.ago
    end

    it 'takes no invitation of the members page: that one carries another role' do
      membership_invitation = in_org do
        create(:invitation, organisation: organisation, email: address, inviter: ada, role: member_role, sent_at: 1.hour.ago)
      end

      start

      expect(invitations_of(address).size).to eq(2)
      expect(links_of(started)).not_to include(membership_invitation.id)
    end

    it 'leaves the person\'s own address out' do
      before = counts

      start(invite_emails: [ben.email.upcase])

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('#conversation-form-error').text).to eq(I18n.t('services.actors.conversations.no_recipients'))
      expect(counts).to eq(before)
    end

    it 'refuses more than ten addresses and an address that is none, and writes nothing' do
      before = counts
      refusals = {
        Array.new(11) { |index| "gast#{index}@example.com" } => I18n.t('services.actors.conversations.too_many_invitations', count: 10),
        [address, 'gast@example'] => I18n.t('services.actors.conversations.invalid_invitation'),
        ['kein Adresse@example.com'] => I18n.t('services.actors.conversations.invalid_invitation')
      }

      Prosopite.pause do
        refusals.each do |emails, text|
          start(invite_emails: emails)

          expect(response).to have_http_status(:unprocessable_content)
          expect(page.at_css('#conversation-form-error').text).to eq(text)
        end
      end
      expect(counts).to eq(before)
      expect(invitation_mails).to be_empty
    end

    it 'keeps the addresses of a refused form as chips' do
      start(invite_emails: [address], body: '')

      expect(response).to have_http_status(:unprocessable_content)
      expect(chips_in(page)).to eq([address])
      expect(page.at_css('[data-conversation-invite-note]')['class'].split).not_to include('hidden')
    end
  end

  describe 'who invites' do
    it 'is never a guest: the start is refused and nothing is written' do
      [ada, gina]
      before = counts
      sign_in gina

      start(recipient_ids: [ada.id])

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('#conversation-form-error').text).to eq(I18n.t('services.actors.conversations.forbidden'))
      expect(counts).to eq(before)
      expect(invitation_mails).to be_empty
      # The form drawn again names the address as dropped and invites nobody, so the
      # sentence that an invitation makes a membership stays hidden.
      expect(page.at_css('[data-conversation-invites-dropped]')).to be_present
      expect(page.at_css('[data-conversation-invite-note]')['class'].split).to include('hidden')
    end

    it 'is nobody whose role takes no seat, nor anybody in the demo' do
      free_role = in_org { create(:role, organisation: organisation, title: 'Freie Rolle', billable: false) }
      sign_in person('Fred', 'Frei', free_role)
      start(recipient_ids: [ada.id])
      expect(response).to have_http_status(:unprocessable_content)

      sign_in ben
      allow(Lalabase::Demo).to receive(:enabled?).and_return(true)
      start(recipient_ids: [ada.id])
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('#conversation-form-error').text)
        .to eq(I18n.t('services.actors.conversations.invitations_unavailable', locale: Lalabase::Demo::LOCALE))
    end

    it 'is offered to invite only where the role takes a seat; a guest gets the field for names alone' do
      ada # an account admin, whom a guest may write to
      sign_in ben
      get new_organisation_conversation_path(organisation)
      expect(page.at_css('[data-conversation-invite-target="offer"]')).to be_present
      expect(page.at_css('template[data-conversation-invite-target="template"]')).to be_present
      expect(page.at_css('#conversation_recipient_search')['placeholder'])
        .to eq(I18n.t('views.organisations.conversations.invitations.search_label'))

      sign_in gina
      get new_organisation_conversation_path(organisation)
      expect(page.at_css('[data-conversation-invite-target="offer"]')).to be_nil
      expect(page.at_css('template[data-conversation-invite-target="template"]')).to be_nil
      expect(page.at_css('#conversation_recipient_search')['placeholder'])
        .to eq(I18n.t('views.organisations.conversations.invitations.search_label_names'))
    end
  end

  describe 'the part of the form a change of "In" loads' do
    def recipients_frame(org, **query)
      get recipients_organisation_conversations_path(org, **query), headers: { 'Turbo-Frame' => 'conversation_recipients' }
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body).at_css('turbo-frame#conversation_recipients')
    end

    it 'keeps the addresses as chips where the person may invite, and names them as dropped where not' do
      in_org(other_organisation) do
        create(:membership, user: ben, organisation: other_organisation, role: Role.guest_for(other_organisation), active: true)
      end
      sign_in ben

      kept = recipients_frame(organisation, invite_emails: [address], from: other_organisation.id)
      expect(chips_in(kept)).to eq([address])
      expect(kept.at_css('[data-conversation-invites-dropped]')).to be_nil

      dropped = recipients_frame(other_organisation, invite_emails: [address], from: organisation.id)
      expect(dropped.css('[data-conversation-invite-chip]')).to be_empty
      expect(dropped.at_css('[data-conversation-invites-dropped]').text.squish)
        .to eq(I18n.t('views.organisations.conversations.invitations.dropped', count: 1, addresses: address, organisation: 'Süd GmbH'))
    end

    it 'shows each listed person\'s shown address for the field, never a hidden login address' do
      in_org { ada.update!(email_visibility: 'none') }
      sign_in ben

      frame = recipients_frame(organisation)

      emails = frame.css('[data-conversation-invite-target="person"]').to_h { |row| [row['data-name'], row['data-shown-email']] }
      expect(emails.fetch('Ada Autorin')).to eq('')
      expect(frame.to_html).not_to include(ada.email)
    end
  end

  describe 'the line of a conversation that waits' do
    def line = page.at_css('[data-conversation-waiting] li')

    # The address is what the person who invited typed. Everybody else reads that an
    # invitation of theirs waits: an address on the line that turned into a name with the
    # acceptance would tie a login address its owner hides to that owner.
    it 'names the address to the person who invited it, and whose invitation it is to everybody else' do
      freeze_time do
        conversation, = waiting_conversation(sent_at: 1.hour.ago, with: [gina, ada])
        valid_until = period_end(1.hour.ago + Invitation::VALIDITY)

        sign_in ben
        get organisation_conversation_path(organisation, conversation)
        expect(line.text.squish).to eq(I18n.t('views.organisations.conversations.invitations.waiting',
                                              address: address, until: valid_until))
        expect(line.at_css('form')).to be_nil

        # Two requests of one kind: what repeats is the request, not a read per row.
        Prosopite.pause do
          [gina, ada].each do |user|
            sign_in user
            get organisation_conversation_path(organisation, conversation)
            expect(line.text.squish).to eq(I18n.t('views.organisations.conversations.invitations.waiting_by',
                                                  name: 'Ben Leser', until: valid_until))
            expect(page.at_css('[data-conversation-waiting]').to_html).not_to include(address)
          end
        end
      end
    end

    it 'says an invitation expired, and offers to send it again to a member whose role takes a seat, not to a guest' do
      conversation, = waiting_conversation(sent_at: 4.days.ago, with: [gina])
      text = I18n.t('views.organisations.conversations.invitations.expired', address: address)

      sign_in ben
      get organisation_conversation_path(organisation, conversation)
      expect(line.text.squish).to eq("#{text} #{I18n.t('views.organisations.conversations.invitations.resend')}")
      expect(line.at_css('form button').text.squish).to eq(I18n.t('views.organisations.conversations.invitations.resend'))

      sign_in gina
      get organisation_conversation_path(organisation, conversation)
      expect(line.text.squish).to eq(I18n.t('views.organisations.conversations.invitations.expired_by', name: 'Ben Leser'))
      expect(line.at_css('form')).to be_nil
    end

    it 'leaves an accepted invitation out' do
      conversation, invitation = waiting_conversation(sent_at: 1.hour.ago)
      invitation.update_column(:accepted_at, Time.current)
      sign_in ben

      get organisation_conversation_path(organisation, conversation)

      expect(page.at_css('[data-conversation-waiting]')).to be_nil
    end

    # In the order they were sent for this conversation, and by address among those sent
    # at once: never by when an invitation was made, which would tell the writer that an
    # address had one already.
    it 'lists the addresses of one start by address, whichever of them had an invitation before' do
      waiting_conversation(sent_at: 1.hour.ago, email: 'zora@example.com')
      sign_in ben

      start(invite_emails: %w[zora@example.com amir@example.com])
      get organisation_conversation_path(organisation, started)

      lines = page.css('[data-conversation-waiting] li').map { |each| each.text.squish }
      expect(lines.map { |each| each[/\S+@example\.com/] }).to eq(%w[amir@example.com zora@example.com])
    end

    it 'lets a reply be written while the conversation waits, and not once the invitation expired' do
      conversation, invitation = waiting_conversation(sent_at: 1.hour.ago)
      sign_in ben
      reply = lambda do
        post organisation_conversation_posts_path(organisation, conversation), params: { post: { body: 'Noch eine Frage.' } },
                                                                               headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
      end

      reply.call
      expect(response).to have_http_status(:ok)

      invitation.update_column(:sent_at, 4.days.ago)
      reply.call
      expect(response).to have_http_status(:unprocessable_content)
    end

    # Nobody can tell whose address an invitation names, so Ada may have invited the
    # login address of Dana, whom she named as well. Once Ada left, Dana is alone: the
    # invitation to her own address brings nobody else in.
    it 'counts no invitation to the writer\'s own address as somebody else to write to' do
      dana = person('Dana', 'Dabei', member_role)
      conversation, = waiting_conversation(sent_at: 1.hour.ago, with: [dana], email: dana.email.upcase, by: ada)
      in_org { Membership.where(user_id: ada.id).update_all(active: false) }
      sign_in dana

      post organisation_conversation_posts_path(organisation, conversation), params: { post: { body: 'Hallo?' } },
                                                                             headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:unprocessable_content)
      expect(in_org { conversation.somebody_else_for?(dana) }).to be(false)
    end

    # A contact address is a text Dana typed, not an account: nobody signs in with it.
    # An invitation to it makes the account of whoever accepts it, somebody other than
    # Dana's account, so Dana is not alone while it can be accepted.
    it 'counts an invitation to the writer\'s contact address as somebody else to write to' do
      dana = person('Dana', 'Dabei', member_role)
      dana.update!(email_visibility: 'contact', contact_email: 'team@example.com')
      conversation, = waiting_conversation(sent_at: 1.hour.ago, with: [dana], email: 'Team@example.com', by: ada)
      in_org { Membership.where(user_id: ada.id).update_all(active: false) }
      sign_in dana

      post organisation_conversation_posts_path(organisation, conversation), params: { post: { body: 'Hallo?' } },
                                                                             headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      expect(in_org { conversation.somebody_else_for?(dana) }).to be(true)
    end
  end

  describe '"Erneut einladen"' do
    # As Turbo submits the button inside the frame: a stream is the first thing it accepts.
    def resend(conversation, invitation)
      post resend_organisation_conversation_invitation_path(organisation, conversation, invitation),
           headers: { 'Turbo-Frame' => "waiting_conversation_#{conversation.id}",
                      'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' }
    end

    it 'sends an expired invitation again: three days from now, one mail naming who sent it, the line drawn again' do
      conversation, invitation = waiting_conversation(sent_at: 4.days.ago, with: [ada])
      sign_in ada

      freeze_time do
        resend(conversation, invitation)

        expect(response).to have_http_status(:ok)
        # The frame as HTML: a stream without a stream element in it would draw nothing.
        expect(response.media_type).to eq('text/html')
        expect(invitation.reload.sent_at).to eq(Time.current)
        # Still Ben's invitation on the line: sending it again shows Ada no address.
        frame = page.at_css("turbo-frame#waiting_conversation_#{conversation.id}")
        expect(frame.at_css('li').text.squish).to eq(I18n.t('views.organisations.conversations.invitations.waiting_by',
                                                            name: 'Ben Leser',
                                                            until: period_end(Invitation::VALIDITY.from_now, reader: ada)))
      end
      expect(invitation_mails).to eq([{ invitation: invitation, inviter: ada }])
    end

    # The answer is a piece of the conversation's page, and that page names its times in
    # the reader's own zone (ReaderTimeZone). Drawn in the zone of the application, the
    # line said one end of the period before the click and another after it.
    it 'names the end of the period in the zone the page names it in, the reader\'s own' do
      ada.update!(timezone: 'Asia/Tokyo')
      conversation, invitation = waiting_conversation(sent_at: 4.days.ago, with: [ada])
      sign_in ada

      freeze_time do
        resend(conversation, invitation)
        answered = page.at_css("turbo-frame#waiting_conversation_#{conversation.id} li").text.squish

        get organisation_conversation_path(organisation, conversation)
        expect(answered).to eq(page.at_css('[data-conversation-waiting] li').text.squish)
        expect(answered).to end_with(I18n.l(Invitation::VALIDITY.from_now.in_time_zone('Asia/Tokyo'), format: :short))
      end
    end

    # One invitation an address can accept per organisation: where another conversation
    # invited the address since, the line takes that invitation, and the expired one does
    # not become valid beside it.
    it 'links the invitation the address can accept already, and makes no second one valid' do
      conversation, expired = waiting_conversation(sent_at: 4.days.ago)
      _elsewhere, current = waiting_conversation(sent_at: 1.hour.ago, by: ada)
      sign_in ben

      resend(conversation, expired)

      expect(response).to have_http_status(:ok)
      expect(in_org { Invitation.redeemable.where(email: address).to_a }).to eq([current])
      expect(links_of(conversation)).to eq([current.id])
      expect(invitation_mails).to eq([{ invitation: current, inviter: ben }])
    end

    # An invitation sent for two conversations runs a period in each. Sent again in one of
    # them, it brings the address into that one: the other one waits for somebody who
    # takes part there to send it again.
    it 'brings the address into this conversation, not into another one the invitation was sent for' do
      elsewhere, invitation = waiting_conversation(sent_at: 50.hours.ago, by: ada)
      sign_in ben
      start
      conversation = started
      expect(links_of(conversation)).to eq([invitation.id])

      klara = travel(Invitation::VALIDITY + 1.hour) do
        # Days later: Ben's session of the start timed out.
        sign_out :user
        sign_in ben
        resend(conversation, invitation)
        expect(response).to have_http_status(:ok)
        accept_by_sign_up(invitation.reload)
      end

      expect(in_org { conversation.visible_to?(klara) }).to be(true)
      expect(in_org { elsewhere.visible_to?(klara) }).to be(false)
    end

    # Accepted through another conversation after its period here had ended: the person
    # joined that one, this one waits as before and says nothing of the other, and sent
    # again it brings them in with an invitation of its own.
    it 'keeps waiting for an invitation accepted through another conversation after its period here ended' do
      elsewhere, invitation = waiting_conversation(sent_at: 50.hours.ago, by: ada)
      sign_in ben
      start
      conversation = started

      travel(30.hours) do
        klara = accept_by_sign_up(invitation)
        expect(in_org { [conversation.visible_to?(klara), elsewhere.visible_to?(klara)] }).to eq([true, false])

        sign_in ada
        get organisation_conversation_path(organisation, elsewhere)
        expect(page.at_css('[data-conversation-waiting] li').text.squish)
          .to eq("#{I18n.t('views.organisations.conversations.invitations.expired', address: address)} " \
                 "#{I18n.t('views.organisations.conversations.invitations.resend')}")

        resend(elsewhere, invitation)
        fresh = invitations_of(address) - [invitation]
        expect(fresh.size).to eq(1)
        expect(links_of(elsewhere)).to eq([fresh.first.id])
        expect(invitation_mails.last).to eq(invitation: fresh.first, inviter: ada)

        sign_in klara
        patch organisation_accept_invitation_path(organisation_id: organisation.id),
              params: { invitation: { token: fresh.first.token, terms_accepted: '1' } }
        expect(in_org { elsewhere.visible_to?(klara) }).to be(true)
      end
    end

    # A pending invitation's role can be changed on the members page, by an admin. Sent
    # again from the line it would carry that role to the address, by a participant who
    # names no role, under a mail that says "as a guest": the address gets a guest
    # invitation of its own, as a new conversation would give it.
    it 'sends no invitation again whose role was changed on the members page: the address gets a guest one' do
      conversation, changed = waiting_conversation(sent_at: 4.days.ago)
      in_org { changed.update!(role: member_role) }
      sign_in ben

      resend(conversation, changed)

      expect(response).to have_http_status(:ok)
      fresh = invitations_of(address) - [changed]
      expect(fresh.map(&:role_id)).to eq([guest_role.id])
      expect(links_of(conversation)).to eq([fresh.first.id])
      expect(changed.reload.sent_at).to be < Invitation::VALIDITY.ago
      expect(invitation_mails).to eq([{ invitation: fresh.first, inviter: ben }])
    end

    # Nobody can tell whose address an invitation names (the answer is the same for
    # every address), so Ben may have invited the login address of a member who takes
    # part already. Her own address is never invited by her, as in the form: the line
    # offers her nothing to send again, and a click sends nothing.
    it 'sends nothing to the address of the person who sends it again, and offers her no button' do
      dana = person('Dana', 'Dabei', member_role)
      conversation, invitation = waiting_conversation(sent_at: 4.days.ago, with: [dana], email: dana.email.upcase)
      sign_in dana

      get organisation_conversation_path(organisation, conversation)
      expect(page.at_css('[data-conversation-waiting] li').text.squish)
        .to eq(I18n.t('views.organisations.conversations.invitations.expired_by', name: 'Ben Leser'))

      expect { resend(conversation, invitation) }.not_to(change { invitation.reload.sent_at })
      expect(response).to have_http_status(:ok)
      expect(invitations_of(dana.email)).to eq([])
      expect(links_of(conversation)).to eq([invitation.id])
      expect(invitation_mails).to be_empty
    end

    it 'sends nothing again for an invitation that can still be accepted' do
      conversation, invitation = waiting_conversation(sent_at: 1.hour.ago)
      sign_in ben

      expect { resend(conversation, invitation) }.not_to(change { invitation.reload.sent_at })

      expect(response).to have_http_status(:ok)
      expect(invitation_mails).to be_empty
    end

    # A participant is answered with the line as it stands: the button sits in a frame, and
    # an answer without the frame would put "Content missing" in its place. Somebody who
    # does not read the conversation gets the 404 of one that does not exist.
    it 'sends nothing for a guest, another conversation\'s invitation, an accepted one or none, ' \
       'and draws the line as it stands' do
      conversation, invitation = waiting_conversation(sent_at: 4.days.ago, with: [gina])
      _other, other_invitation = waiting_conversation(sent_at: 4.days.ago, email: 'andere@example.com')
      # Accepted within its period here: the person joined, and the conversation waits for nobody.
      accepted_conversation, accepted = waiting_conversation(sent_at: 4.days.ago, email: 'angenommen@example.com')
      accepted.update_column(:accepted_at, 4.days.ago + 1.hour)
      sent = [invitation, other_invitation, accepted].map(&:sent_at)

      Prosopite.pause do
        [[gina, conversation, invitation], [ben, conversation, other_invitation],
         [ben, accepted_conversation, accepted], [ben, conversation, SecureRandom.uuid]].each do |user, at, which|
          sign_in user
          resend(at, which)
          expect(response).to have_http_status(:ok), "#{user.first_name} at #{which}"
          expect(page.at_css("turbo-frame#waiting_conversation_#{at.id}")).to be_present
        end
        sign_in ada
        resend(conversation, invitation)
        expect(response).to have_http_status(:not_found)
      end
      ids = [invitation, other_invitation, accepted].map(&:id)
      expect(in_org { Invitation.where(id: ids).pluck(:id, :sent_at).to_h }.values_at(*ids)).to eq(sent)
      expect(invitation_mails).to be_empty
    end
  end

  describe 'accepting' do
    it 'brings a new person into the conversation through the sign-up form with the token, as a guest' do
      sign_in ben
      start
      conversation = started
      invitation = invitations_of(address).sole
      sign_out ben

      expect do
        post user_registration_path, params: {
          token: invitation.token,
          user: { first_name: 'Klara', last_name: 'Kundin', password: 'securePassword1!',
                  password_confirmation: 'securePassword1!', terms_accepted: '1' }
        }.merge(bot_trap_params)
      end.not_to change(SeatEvent, :count)

      klara = User.find_by(email: address)
      expect(in_org { conversation.visible_to?(klara) }).to be(true)
      expect(in_org { Membership.find_by(user: klara, organisation: organisation).role_id }).to eq(guest_role.id)
    end

    # A deleted conversation takes its row along. When it was the last one to send the
    # invitation, the invitation keeps that moment as its own while the period left in
    # another conversation ends: the token brings nobody in any more, and its page says
    # so before a form is filled in, as for an invitation that expired.
    it 'treats the token as expired once no period of it runs, after the conversation that sent it last was deleted' do
      elsewhere, invitation = waiting_conversation(sent_at: 50.hours.ago, by: ada)
      sign_in ben
      start
      in_org { Conversation.find(started.id).destroy! }
      sign_out :user

      get new_user_registration_path(token: invitation.token)
      expect(page.at_css('.lp-field-static')&.text).to eq(address)

      travel(30.hours) do
        expect(in_org { invitation.reload.out_of_date? }).to be(false)

        get new_user_registration_path(token: invitation.token)
        expect(page.at_css('.lp-field-static')).to be_nil
        expect(in_org { elsewhere.waiting_invitations.sole.running? }).to be(false)
      end
    end

    # The link of the mail leads to the acceptance page, which shows its form for any
    # token it finds. Sent there for an invitation no period of which runs, the refusal
    # is a sentence, as for an invitation that cannot be accepted.
    it 'answers the acceptance page of such a token with a sentence' do
      _elsewhere, invitation = waiting_conversation(sent_at: 50.hours.ago, by: ada)
      sign_in ben
      start
      in_org { Conversation.find(started.id).destroy! }
      sign_out :user

      travel(30.hours) do
        patch organisation_accept_invitation_path(organisation_id: organisation.id), params: {
          invitation: { token: invitation.token, first_name: 'Klara', last_name: 'Kundin', password: 'securePassword1!',
                        password_confirmation: 'securePassword1!', terms_accepted: '1' }
        }
      end

      expect(response.body).to include(CGI.escapeHTML(I18n.t('flash.accept_invitations.invalid_invitation')))
      expect(response.body).not_to include('invitation_out_of_date')
      expect(User.find_by(email: address)).to be_nil
    end

    it 'keeps the role of a member Ben may not see, who accepts on the acceptance page' do
      sign_in ben
      start(invite_emails: [cleo.email])
      conversation = started
      invitation = invitations_of(cleo.email).sole
      sign_in cleo

      expect do
        patch organisation_accept_invitation_path(organisation_id: organisation.id),
              params: { invitation: { token: invitation.token, terms_accepted: '1' } }
      end.not_to change(SeatEvent, :count)

      expect(in_org { conversation.visible_to?(cleo) }).to be(true)
      expect(in_org { Membership.find_by(user: cleo, organisation: organisation).role_id }).to eq(member_role.id)
    end

    # The page of the conversation hears the acceptance as a new post (the system entry):
    # the answer that draws it draws the line again, which then waits for nobody.
    it 'draws the line of the open conversation again with the entry of the acceptance' do
      sign_in ben
      start(invite_emails: [cleo.email])
      conversation = started
      invitation = invitations_of(cleo.email).sole
      sign_in cleo
      patch organisation_accept_invitation_path(organisation_id: organisation.id),
            params: { invitation: { token: invitation.token, terms_accepted: '1' } }

      sign_in ben
      get timeline_organisation_conversation_path(organisation, conversation, after: 1),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      stream = page.css('turbo-stream').find { |each| each['targets'].to_s.end_with?("#waiting_conversation_#{conversation.id}") }
      expect(stream&.[]('action')).to eq('replace')
      expect(stream.at_css('template').inner_html).not_to include(cleo.email)
    end
  end

  # The period of an invitation into a conversation runs per conversation, and an account
  # admin does not read the conversations it was sent for: the members page lists it and
  # can withdraw it, and the line of a conversation sends it again.
  it 'is not sent again from the members page' do
    _conversation, invitation = waiting_conversation(sent_at: 4.days.ago)
    sign_in ada

    get organisation_memberships_path(organisation)
    row = page.css('.members-invitation-row').find { |each| each.text.include?(address) }
    expect(row.css('form').pluck('action')).not_to include(resend_organisation_invitation_path(organisation, invitation))

    post resend_organisation_invitation_path(organisation, invitation)
    expect(invitation.reload.sent_at).to be < Invitation::VALIDITY.ago
    expect(invitation_mails).to be_empty
  end

  it 'is closed while conversations are switched off' do
    conversation, invitation = waiting_conversation(sent_at: 4.days.ago)
    sign_in ben
    switch_conversations(on: false)

    post resend_organisation_conversation_invitation_path(organisation, conversation, invitation)

    expect(response).to have_http_status(:not_found)
    expect(invitation.reload.sent_at).to be < Invitation::VALIDITY.ago
  end
end
