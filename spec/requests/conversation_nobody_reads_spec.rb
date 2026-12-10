# frozen_string_literal: true

require 'rails_helper'

# What:  a conversation whose last reader went: removed from the organisation,
#        deactivated, or erased with their account. Nobody reads it any more.
#        It stays stored, whole, and nobody reaches it: not the people who took
#        part, not an account admin who never did, not a member with every
#        right on the project it carries as its label. And the way back: the
#        last reader comes back, or a newcomer accepts an invitation into it,
#        and reads it at once, told that nobody else reads it yet.
# Why:   who reads a conversation is one rule (Conversation.visible_to): a
#        participant row, an active membership, an account. A conversation
#        nobody reads must not open for an admin or through its label, and
#        nothing may delete or empty it: whoever comes back finds it as it was.
#        frozen_at only says since when nobody reads it; it closes no door.
# How:   requests at every door of the web and of a token. After the last reader
#        went, each door answers every person exactly as it answers an id that
#        names nothing (status and redirect), and in the same example the same
#        door answered the last reader before they went. The ways back set
#        frozen_at by hand and run no job.
RSpec.describe 'A conversation nobody reads', :ci_guard, :conversations_on, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  include_context 'with conversations over a token'

  let(:project) { in_org(north) { create(:project, organisation: north, name: 'Relaunch-Zebra') } }
  let(:other_project) { in_org(north) { create(:project, organisation: north, name: 'Intern-Okapi') } }
  let(:member_role) { in_org(north) { create(:role, organisation: north) } }
  # Takes part for a while in the table of the doors, and is proposed as a successor.
  let(:cleo) { member('Cleo', 'Clausen') }
  # Proposed as a successor and declined.
  let(:dan) { member('Dan', 'Dachs') }
  # Every right on the project the conversation is labelled with, and no part in it.
  let(:finn) { member('Finn', 'Fuchs', projects: [project]) }
  # The author (Ada, an account admin) starts it with the reader (Lea, a member);
  # Ada is the last reader, Lea leaves before her. `third` (Ben) is an account
  # admin who never takes part.
  let(:conversation) do
    start_conversation(north, from: author, to: [reader], title: 'Budget-Giraffe', body: 'Das Angebot steht.', project: project)
  end
  let(:view) { 'c3' * 16 }

  before do
    Prosopite.pause # the layout's render path repeats reads that are not this spec's
    [cleo, dan, finn]
    conversation
    write(conversation, from: reader, body: 'Danke, ich lese mit.')
  end

  after do
    Prosopite.resume
    travel_back
  end

  def every_right = %w[tickets notes chats documents members documentation meetings].to_h { |area| [:"#{area}_access", 'read_write'] }

  def member(first_name, last_name, projects: [])
    create(:user, first_name: first_name, last_name: last_name).tap do |user|
      in_org(north) do
        create(:membership, user: user, organisation: north, role: member_role, active: true)
        projects.each { |each_project| create(:project_permission, user: user, project: each_project, **every_right) }
      end
    end
  end

  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html' }
  def opening = { conversation_view: view }
  def newest = posts_of(conversation).last
  def page = Nokogiri::HTML(response.body)
  def membership_of(user) = Membership.find_by!(user_id: user.id, organisation_id: north.id)
  def participants = in_org(north) { ConversationParticipant.where(conversation_id: conversation.id).pluck(:user_id) }
  def row_of(user) = in_org(north) { Notification.find_by!(recipient_id: user.id, notifiable_type: 'Conversation', notifiable_id: conversation.id) }
  def alone_notice = page.at_css("turbo-frame#alone_conversation_#{conversation.id}")

  # The participation of `person` ends through "+ Person" of the head, written as `by`.
  def remove_from_conversation!(person, by: author)
    in_org(north) do
      result = Actors::RemoveConversationParticipant.call(conversation: Conversation.find(conversation.id),
                                                          person: User.find(person.id), current_user: User.find(by.id))
      expect(result).to be_success
    end
  end

  # The three ways the last reader goes.
  def go!(way)
    case way
    when :removal
      in_org(north) do
        removal = RemoveMembershipService.new(membership: membership_of(author), admin: User.find(third.id))
        expect(removal.call).to be(true), removal.errors.inspect
      end
    when :deactivation
      in_org(north) { membership_of(author).update!(active: false) }
    when :erasure
      User.find(author.id).soft_delete_and_anonymize!
    end
    expect(in_org(north) { Conversation.find(conversation.id).visible_participants }).to be_empty
  end

  # Everybody who may still knock once the last reader went: the people who took
  # part and can still sign in, an account admin who never took part, and a
  # member with every right on the labelled project.
  def knocking(way, took_part: [reader])
    took_part + (way == :erasure ? [] : [author]) + [third, finn]
  end

  # What the conversation holds and what its people marked in it.
  def stored
    in_org(north) do
      found = Conversation.find(conversation.id)
      { title: found.title, project: found.project_id,
        posts: ConversationPost.where(conversation_id: found.id).count,
        people: ConversationParticipant.where(conversation_id: found.id).order(:user_id)
                                       .pluck(:user_id, :last_read_position, :archived_at),
        mutes: found.notification_subscriptions.count,
        proposals: ConversationSuccessorProposal.where(conversation_id: found.id).order(:id).pluck(:id, :decision),
        invitations: ConversationInvitation.where(conversation_id: found.id).order(:id).pluck(:id, :sent_at) }
    end
  end

  # What a web door answered: its status and where it sends, the id it was asked
  # about taken out. The lane of the list answers 200 for an id it does not draw,
  # so its frame is compared as well.
  def web_answer(door, id)
    answer = [response.status, response.location.to_s.gsub(id.to_s, 'ID')]
    door == 'the lane of the list' && response.ok? ? answer + [response.body.gsub(id.to_s, 'ID')] : answer
  end

  # A token door's answer: its status and its JSON, the id taken out.
  def token_answer(id) = [response.status, response.body.gsub(id.to_s, 'ID')]

  # Each door as `person`, for this conversation and for an id that names nothing.
  # A refusal renders the debug page and signs the session out: signed in again
  # before every request.
  def expect_web_like_nothing(person, doors)
    unknown = SecureRandom.uuid
    doors.each do |door, request|
      answers = [conversation.id, unknown].map do |id|
        sign_in User.find(person.id)
        request.call(id)
        web_answer(door, id)
      end
      expect(answers.first).to eq(answers.last),
                               "#{door} answered #{answers.first.first(2)} to #{person.first_name}, and #{answers.last.first(2)} for an id that names nothing"
    end
  end

  def expect_token_like_nothing(person, doors)
    unknown = SecureRandom.uuid
    doors.each do |door, request|
      answers = [conversation.id, unknown].map do |id|
        request.call(id)
        token_answer(id)
      end
      expect(answers.first).to eq(answers.last), "#{door} answered #{answers.first} to #{person.first_name}, and #{answers.last} for nothing"
    end
  end

  # Every door of the web inside the organisation, as a request sent by hand.
  # Each takes the id of the conversation it knocks at.
  def web_doors(proposal: nil, label: other_project, removing: reader, invitation: nil)
    {
      'the page' => ->(id) { get organisation_conversation_path(north, id) },
      'the lane of the list' => ->(id) { get organisation_conversations_path(north, conversation: id), headers: { 'Turbo-Frame' => 'ticket_pane' } },
      'the conversation in the lane' => lambda { |id|
        get organisation_conversation_path(north, id, frame: 'content'), headers: { 'Turbo-Frame' => 'ticket_display_frame' }
      },
      'a further page of posts' => lambda { |id|
        get timeline_organisation_conversation_path(north, id, before: newest.position, **opening), headers: stream_headers
      },
      'the read' => ->(id) { patch read_organisation_conversation_path(north, id), params: { up_to: newest.id, **opening }, headers: stream_headers },
      'a reply' => lambda { |id|
        post organisation_conversation_posts_path(north, id), params: { post: { body: 'Eine Antwort.' }, **opening }, headers: stream_headers
      },
      'a new title' => lambda { |id|
        patch organisation_conversation_path(north, id), params: { conversation: { title: 'Budget-Giraffe neu' }, **opening }, headers: stream_headers
      },
      'a new label' => lambda { |id|
        patch organisation_conversation_path(north, id), params: { conversation: { project_id: label.id }, **opening }, headers: stream_headers
      },
      'mute' => ->(id) { patch mute_organisation_conversation_path(north, id), params: opening, headers: stream_headers },
      'unmute' => ->(id) { patch unmute_organisation_conversation_path(north, id), params: opening, headers: stream_headers },
      'archive' => ->(id) { patch archive_organisation_conversation_path(north, id), params: opening, headers: stream_headers },
      'unarchive' => ->(id) { patch unarchive_organisation_conversation_path(north, id), params: opening, headers: stream_headers },
      'the participants panel' => ->(id) { get new_organisation_conversation_participant_path(north, id, **opening), headers: stream_headers },
      'adding a person' => lambda { |id|
        post organisation_conversation_participants_path(north, id), params: { participant: { user_id: cleo.id }, **opening }, headers: stream_headers
      },
      'removing a person' => lambda { |id|
        delete organisation_conversation_participant_path(north, id, removing.id), params: opening, headers: stream_headers
      },
      'sending an invitation again' => lambda { |id|
        post resend_organisation_conversation_invitation_path(north, id, invitation.id),
             headers: { 'Turbo-Frame' => "waiting_conversation_#{id}", 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' }
      },
      'accepting a successor' => lambda { |id|
        patch accept_organisation_conversation_successor_proposal_path(north, id, proposal.id), params: opening, headers: stream_headers
      },
      'declining a successor' => lambda { |id|
        patch decline_organisation_conversation_successor_proposal_path(north, id, proposal.id), params: opening, headers: stream_headers
      }
    }
  end

  # The door as the last reader, while they still read: it gets through.
  def as_last_reader(door, **targets)
    sign_in User.find(author.id)
    web_doors(**targets).fetch(door).call(conversation.id)
    expect(response.status).to be_between(200, 299), "#{door} answered #{response.status} to the last reader"
  end

  def propose(candidate)
    in_org(north) do
      ConversationSuccessorProposal.create!(conversation: Conversation.find(conversation.id), candidate: candidate, proposed_by: third)
    end
  end

  def decision_of(proposal) = in_org(north) { ConversationSuccessorProposal.find(proposal.id).decision }
  def muted? = in_org(north) { Conversation.find(conversation.id).muted_by?(author) }
  def archived? = in_org(north) { Conversation.find(conversation.id).archived_by?(author) }

  # An invitation into the conversation for an address nobody has yet, sent `sent_at`.
  def invite(sent_at:, email: 'gast@example.com')
    in_org(north) do
      create(:invitation, organisation: north, email: email, inviter: author, conversation_only: true,
                          role: Role.guest_for(north), sent_at: sent_at).tap do |sent|
        create(:conversation_invitation, conversation: Conversation.find(conversation.id), invitation: sent, added_by: author)
      end
    end
  end

  def invitation_sent_at(invitation)
    in_org(north) { ConversationInvitation.find_by!(conversation_id: conversation.id, invitation_id: invitation.id).sent_at }
  end

  # The list of the organisation or the one above them as `person` sees it: status,
  # where it sends, and the conversations it names as rows.
  def list_as(person, path)
    sign_in User.find(person.id)
    get path
    rows = page.css('[data-conversation-row]').pluck('data-conversation-row') if response.ok?
    [response.status, response.location, rows]
  end

  def lists_of(people)
    people.index_with do |person|
      { 'the list of the organisation' => list_as(person, organisation_conversations_path(north)),
        'the list above the organisations' => list_as(person, all_conversations_path) }
    end
  end

  # The token doors, each sent with `pat`.
  def token_doors(pat)
    {
      'one conversation' => ->(id) { get "/api/v1/conversations/#{id}", headers: bearer(pat) },
      'its posts' => ->(id) { get "/api/v1/conversations/#{id}/posts", headers: bearer(pat) },
      'its read' => ->(id) { post "/api/v1/conversations/#{id}/read", params: { up_to: newest.id }.to_json, headers: json_headers(pat) },
      'a new message' => ->(id) { post "/api/v1/conversations/#{id}/posts", params: { body: 'Über den Schlüssel.' }.to_json, headers: json_headers(pat) }
    }
  end

  def token_list(pat)
    get '/api/v1/conversations', headers: bearer(pat)
    expect(response).to have_http_status(:ok)
    expect(meta['total']).to eq(data.size)
    data.pluck('id')
  end

  # The web lists a conversation's inbox row only where conversations are off in
  # its organisation: where they are on, the conversation has a list of its own
  # and the inbox leaves its row out for everybody (Inbox::ListedElsewhere). So
  # the inbox of the web is read with them off, as an instance may switch them
  # at any time: the switch writes and deletes nothing.
  def conversations_off
    switch_conversations(on: false)
    north.update_columns(conversations_enabled: false)
    yield
  ensure
    north.update_columns(conversations_enabled: true)
    switch_conversations(on: true)
  end

  def every_state = Inbox::MasterListPresenter::STATUS_VIEWS.fetch('all')

  # [listed, unread count] of an inbox page, or :closed where the page does not open.
  def inbox_listing(row)
    return :closed unless response.ok?

    doc = Nokogiri::HTML5(response.body)
    [doc.css('.inbox-row').pluck('data-notification-id').include?(row.id), doc.at_css('#inbox_unread_count').text.strip.to_i]
  end

  # Where the row of `person` stands: listed and counted on each surface that
  # shows such a row, the web and a token.
  def inbox_surfaces(person, row, pat)
    surfaces = {}
    conversations_off do
      sign_in User.find(person.id)
      get organisation_notifications_path(north, state_filters: every_state)
      surfaces['the inbox of the organisation'] = inbox_listing(row)
      get stats_organisation_notifications_path(north), headers: { 'Accept' => 'application/json' }
      surfaces['the numbers of that inbox'] = response.ok? ? response.parsed_body['unread_count'] : :closed
      get all_inboxes_path(state_filters: every_state)
      surfaces['the inbox above the organisations'] = inbox_listing(row)
    end
    get '/api/v1/notifications', params: { status: 'all' }, headers: bearer(pat)
    expect(response).to have_http_status(:ok)
    surfaces['the token inbox'] = [data.pluck('id').include?(row.id), meta['unread_total']]
    surfaces
  end

  shared_examples 'a conversation nobody reaches' do
    it 'answers every web door of the organisation like an id that names nothing, after the same door let the last reader in' do
      waiting = invite(sent_at: 4.days.ago)
      sent_before = invitation_sent_at(waiting)

      # The last reader, while Lea still reads with her.
      as_last_reader('the page')
      as_last_reader('the lane of the list')
      expect(page.at_css('turbo-frame#ticket_pane turbo-frame#ticket_display_frame')).to be_present
      as_last_reader('the conversation in the lane')
      as_last_reader('a further page of posts')
      expect { as_last_reader('the read') }.to change { read_mark(conversation, author) }.to(newest.position)
      expect { as_last_reader('a reply') }.to change { stored[:posts] }.by(1)
      as_last_reader('a new title')
      as_last_reader('a new label')
      expect(stored.values_at(:title, :project)).to eq(['Budget-Giraffe neu', other_project.id])
      as_last_reader('a new label', label: project)
      expect(stored[:project]).to eq(project.id)
      as_last_reader('mute')
      expect(muted?).to be(true)
      as_last_reader('unmute')
      expect(muted?).to be(false)
      as_last_reader('archive')
      expect(archived?).to be(true)
      as_last_reader('unarchive')
      expect(archived?).to be(false)
      as_last_reader('the participants panel')
      as_last_reader('adding a person')
      expect(participants).to include(cleo.id)
      as_last_reader('removing a person', removing: reader)
      as_last_reader('removing a person', removing: cleo)
      expect(participants).to eq([author.id])

      # Alone now (the invitation's period ended): an admin's proposals.
      declined = propose(dan)
      as_last_reader('declining a successor', proposal: declined)
      expect(decision_of(declined)).to eq(ConversationSuccessorProposal::DECLINED)
      accepted = propose(cleo)
      as_last_reader('accepting a successor', proposal: accepted)
      expect(decision_of(accepted)).to eq(ConversationSuccessorProposal::ACCEPTED)
      expect(participants).to contain_exactly(author.id, cleo.id)
      as_last_reader('removing a person', removing: cleo)
      expect(participants).to eq([author.id])
      as_last_reader('sending an invitation again', invitation: waiting)
      expect(invitation_sent_at(waiting)).to be > sent_before

      go!(way)

      standing = propose(dan)
      before_state = stored
      knocking(way, took_part: [reader, cleo]).each do |person|
        expect_web_like_nothing(person, web_doors(proposal: standing, invitation: waiting))
      end
      expect(stored).to eq(before_state)
      expect(decision_of(standing)).to be_nil
    end

    it 'is a row of neither list, of the organisation or above them, for anybody, beside its row for the last reader before' do
      before_lists = lists_of(knocking(way) | [author])
      expect(before_lists.dig(author, 'the list of the organisation').last).to include(conversation.id)
      expect(before_lists.dig(author, 'the list above the organisations').last).to include(conversation.id)

      remove_from_conversation!(reader)
      go!(way)

      after_lists = lists_of(knocking(way))
      after_lists.each do |person, lists|
        lists.each do |list, (status, location, rows)|
          expect(rows.to_a).not_to include(conversation.id), "#{list} names it to #{person.first_name}"
          was_status, was_location, was_rows = before_lists.dig(person, list)
          if person == author && list == 'the list of the organisation'
            # The organisation is closed to the last reader as a whole: its list
            # answers as any of its pages does.
            sign_in User.find(author.id)
            get organisation_notifications_path(north)
            expect([status, location]).to eq([response.status, response.location]), "#{list} for #{person.first_name}"
          else
            expected = [was_status, was_location, was_rows&.excluding(conversation.id)]
            expect([status, location, rows]).to eq(expected), "#{list} changed for #{person.first_name} beyond the conversation"
          end
        end
      end
    end

    # The doors above close for a deactivated or erased person before they ask the
    # rule (the organisation, the reach of a token). The rule itself, which a job or
    # a mail asks with no gate in front, says nobody as well.
    it 'is listed by the read rule itself for nobody, beside the last reader before' do
      people = knocking(way) | [author]
      listed = lambda {
        people.select do |person|
          in_org(north) { Conversation.visible_to(User.find_by(id: person.id)).exists?(conversation.id) }
        end
      }
      expect(listed.call).to contain_exactly(author, reader)

      remove_from_conversation!(reader)
      go!(way)

      expect(listed.call).to be_empty
    end

    it 'answers every token door like an id that names nothing, after the same door let the last reader in' do
      tokens = (knocking(way) | [author]).index_with do |person|
        token_for(person, organisations: person.in?([reader, author, third]) ? [north, south, quiet] : [north])
      end
      before_rows = tokens.transform_values { |pat| token_list(pat) }
      expect(before_rows.fetch(author)).to include(conversation.id)

      doors = token_doors(tokens.fetch(author))
      ['one conversation', 'its posts'].each do |door|
        doors.fetch(door).call(conversation.id)
        expect(response).to have_http_status(:ok), "#{door} answered #{response.status} to the last reader"
      end
      expect { doors.fetch('its read').call(conversation.id) }.to change { read_mark(conversation, author) }.to(newest.position)
      expect(response).to have_http_status(:ok)
      expect { doors.fetch('a new message').call(conversation.id) }.to change { stored[:posts] }.by(1)
      expect(response).to have_http_status(:created)

      remove_from_conversation!(reader)
      go!(way)

      before_state = stored
      knocking(way).each do |person|
        pat = tokens.fetch(person)
        expect(token_list(pat)).to eq(before_rows.fetch(person).excluding(conversation.id)), "the list of #{person.first_name}"
        expect_token_like_nothing(person, token_doors(pat))
      end
      expect(stored).to eq(before_state)
    end

    # The inbox above the organisations reads in a transaction of its own (repeatable
    # read), which cannot open inside the transaction of a spec.
    context 'in the inboxes', :real_transactions do
      it 'lists and counts no inbox row about it, over the web and over a token, beside those rows while they still read' do
        rows = { author => row_of(author), reader => row_of(reader) }
        tokens = rows.keys.index_with { |person| token_for(person) }
        reading = { 'the inbox of the organisation' => [true, 1], 'the numbers of that inbox' => 1,
                    'the inbox above the organisations' => [true, 1], 'the token inbox' => [true, 1] }
        rows.each do |person, row|
          expect(inbox_surfaces(person, row, tokens.fetch(person))).to eq(reading), "while #{person.first_name} reads"
        end

        remove_from_conversation!(reader)
        go!(way)

        gone = { 'the inbox of the organisation' => [false, 0], 'the numbers of that inbox' => 0,
                 'the inbox above the organisations' => [false, 0], 'the token inbox' => [false, 0] }
        expect(inbox_surfaces(reader, rows.fetch(reader), tokens.fetch(reader))).to eq(gone)
        next if way == :erasure

        # The organisation is closed to the last reader as a whole.
        expect(inbox_surfaces(author, rows.fetch(author), tokens.fetch(author)))
          .to eq(gone.merge('the inbox of the organisation' => :closed, 'the numbers of that inbox' => :closed))
      end
    end

    it 'is still stored with its posts and their text a year later, after every recurring job of the conversations ran, and still nobody reaches it' do
      remove_from_conversation!(reader)
      go!(way)
      post_ids = posts_of(conversation).map(&:id)
      texts = ActionText::RichText.where(record_type: 'ConversationPost', record_id: post_ids).count
      expect(texts).to be_positive

      travel_to(1.year.from_now) do
        Conversations::AloneSweepJob.perform_now
        Conversations::MailSweepJob.perform_now

        expect(ActsAsTenant.without_tenant { Conversation.exists?(conversation.id) }).to be(true)
        expect(posts_of(conversation).map(&:id)).to eq(post_ids)
        expect(ActionText::RichText.where(record_type: 'ConversationPost', record_id: post_ids).count).to eq(texts)
        knocking(way).each { |person| expect_web_like_nothing(person, web_doors.slice('the page')) }
      end
    end
  end

  {
    removal: 'is removed from the organisation',
    deactivation: 'is deactivated',
    erasure: 'erases their account'
  }.each do |each_way, words|
    context "when the last reader #{words}" do
      let(:way) { each_way }

      it_behaves_like 'a conversation nobody reaches'
    end
  end

  describe 'the way back' do
    # Since when nobody reads it: the mark a job writes, set here by hand.
    def mark_nobody_reads!
      in_org(north) { Conversation.where(id: conversation.id).update_all(frozen_at: Time.current) }
    end

    it 'lets the last reader read at once when they are active again a year later, tells them they are alone, and lets them add somebody and write' do
      remove_from_conversation!(reader)
      go!(:deactivation)
      mark_nobody_reads!

      travel_to(1.year.from_now) do
        in_org(north) { membership_of(author).update!(active: true) }

        sign_in User.find(author.id)
        get organisation_conversation_path(north, conversation)
        expect(response).to have_http_status(:ok)
        expect(alone_notice['data-alone-state']).to eq('alone')
        expect(alone_notice.at_css('[data-conversation-alone]')).to be_present

        sign_in User.find(author.id)
        post organisation_conversation_participants_path(north, conversation), params: { participant: { user_id: cleo.id }, **opening },
                                                                               headers: stream_headers
        expect(response).to have_http_status(:ok)
        expect(participants).to contain_exactly(author.id, cleo.id)

        sign_in User.find(author.id)
        expect do
          post organisation_conversation_posts_path(north, conversation), params: { post: { body: 'Wieder da.' }, **opening },
                                                                          headers: stream_headers
        end.to change { stored[:posts] }.by(1)
        expect(newest.attributes.slice('user_id', 'kind')).to eq('user_id' => author.id, 'kind' => 'message')
        expect(newest.content.to_plain_text).to eq('Wieder da.')
      end
    end

    it 'lets somebody who accepts an invitation into it while its period there runs read it, and tells them they are alone' do
      sent = invite(sent_at: 1.hour.ago)
      remove_from_conversation!(reader)
      go!(:removal)
      mark_nobody_reads!

      guest = create(:user, email: 'gast@example.com', first_name: 'Gina', last_name: 'Gast')
      result = in_org(north) { Actors::AcceptInvitation.new(invitation: Invitation.find(sent.id), current_user: guest).call }
      expect(result).to be_success
      expect(participants).to eq([guest.id])

      sign_in guest
      get organisation_conversation_path(north, conversation)
      expect(response).to have_http_status(:ok)
      expect(alone_notice['data-alone-state']).to eq('alone')
      expect(alone_notice.at_css('[data-conversation-alone]')).to be_present
    end
  end
end
