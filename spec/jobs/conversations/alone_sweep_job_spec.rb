# frozen_string_literal: true

require 'rails_helper'

# What:  Conversations::AloneSweepJob, the hourly run that ends participations
#        whose membership is gone and tells somebody who is left alone in a
#        conversation, ONE mail per spell (ConversationMailer#left_alone).
# Why:   a person alone in a conversation writes into nothing. Nothing else
#        tells them: a deactivation and an invitation that expires write no
#        entry, and the page only says it to somebody who opens it.
# How:   the people come and go through the doors the application has (the end
#        of a membership, "+ Person", a deactivation, an invitation's period);
#        the job runs as the worker runs it, without a tenant, and what it
#        enqueues is read from the queue. Prosopite is paused: the job asks
#        every row again under the lock of its conversation, one by one, on
#        purpose (the statements of a run are counted below instead).
RSpec.describe Conversations::AloneSweepJob, :ci_guard, type: :job do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:ada) { member('Ada', 'Autorin') }
  let(:ben) { member('Ben', 'Leser') }
  let(:conversation) { conversation_with(ada, ben, title: 'Angebot') }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    switch_conversations(on: false)
    Prosopite.pause
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def member(first, last, org = organisation)
    create(:user, first_name: first, last_name: last).tap do |user|
      in_org(org) { create(:membership, user: user, organisation: org, role: create(:role, organisation: org), active: true) }
    end
  end

  def conversation_with(*people, title: nil, org: organisation)
    in_org(org) do
      create(:conversation, organisation: org, creator: people.first, title: title).tap do |created|
        people.each { |user| create(:conversation_participant, conversation: created, user: user) }
      end
    end
  end

  def row(conversation, user)
    ActsAsTenant.without_tenant { ConversationParticipant.find_by(conversation_id: conversation.id, user_id: user.id) }
  end

  def membership_of(user, org = organisation) = Membership.find_by!(user_id: user.id, organisation_id: org.id)
  def end_membership(user, org = organisation) = in_org(org) { membership_of(user, org).destroy! }
  def set_active(user, active, org = organisation) = membership_of(user, org).update_columns(active: active)

  # Runs the job as the worker does (no tenant) and returns the params of the
  # mails it enqueued.
  def sweep
    clear_enqueued_jobs
    ActsAsTenant.current_tenant = nil
    described_class.perform_now
    enqueued_jobs.select { |job| job[:job] == ConversationMailer.delivery_job }.map do |job|
      mailer, action, _delivery, arguments = ActiveJob::Arguments.deserialize(job[:args])
      expect([mailer, action]).to eq(%w[ConversationMailer left_alone])
      arguments[:params]
    end
  end

  def named(mail) = mail[:conversations].map { |each| each['id'] }

  def invite_into(conversation, sent_at:, by: ada, email: 'neu@example.com')
    in_org do
      invitation = create(:invitation, organisation: organisation, email: email, conversation_only: true,
                                       sent_at: sent_at, inviter: by)
      create(:conversation_invitation, conversation: conversation, invitation: invitation, sent_at: sent_at, added_by: by)
    end
  end

  describe 'a spell' do
    it 'mails the one who is left once, naming who left, and nothing at the next run' do
      conversation
      expect(sweep).to be_empty

      end_membership(ben)
      mails = sweep

      expect(mails.size).to eq(1)
      mail = mails.sole
      expect(mail[:user]).to eq(ada)
      expect(mail[:organisation]).to eq(organisation)
      expect(mail[:conversations]).to eq([{ 'id' => conversation.id, 'title' => 'Angebot', 'people_ids' => [],
                                            'departed_id' => ben.id, 'unread' => 0 }])
      expect(row(conversation, ada).alone_notified_at).to be_present
      expect(sweep).to be_empty
    end

    it 'mails nobody while an invitation runs there, and the one who waits once its period ended' do
      waiting = conversation_with(ada, title: 'Warte-Gnu')
      invite_into(waiting, sent_at: 1.hour.ago)

      expect(sweep).to be_empty
      expect(row(waiting, ada).alone_notified_at).to be_nil

      travel(Invitation::VALIDITY) do
        mail = sweep.sole
        expect(mail[:user]).to eq(ada)
        expect(mail[:conversations].sole).to include('id' => waiting.id, 'departed_id' => nil)
      end
    end

    it 'counts an invitation to the address the person signs in with as nobody' do
      waiting = conversation_with(ada, title: 'Selbst')
      invite_into(waiting, sent_at: 1.hour.ago, email: ada.email.upcase)

      expect(named(sweep.sole)).to eq([waiting.id])
    end

    it 'clears the mark once somebody reads again, and mails a second spell again' do
      conversation
      set_active(ben, false)
      expect(sweep.sole[:conversations].sole).to include('id' => conversation.id, 'departed_id' => nil)

      set_active(ben, true)
      expect(sweep).to be_empty
      expect(row(conversation, ada).alone_notified_at).to be_nil

      set_active(ben, false)
      expect(named(sweep.sole)).to eq([conversation.id])
      expect(row(conversation, ada).alone_notified_at).to be_present
    end

    # An account admin, whom "+ Person" offers to everybody (Conversations::Recipients).
    it 'clears the mark once somebody is added' do
      dora = create(:user, first_name: 'Dora', last_name: 'Dazu')
      in_org do
        create(:membership, user: dora, organisation: organisation, active: true,
                            role: create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE))
      end
      conversation
      end_membership(ben)
      expect(named(sweep.sole)).to eq([conversation.id])

      in_org do
        result = Actors::AddConversationParticipant.call(conversation: Conversation.find(conversation.id), person: dora.id,
                                                         current_user: User.find(ada.id))
        raise result.errors.to_s unless result.success?
      end

      expect(sweep).to be_empty
      expect(row(conversation, ada).alone_notified_at).to be_nil
    end

    it 'keeps the mark of a spell that ended and began again between two runs' do
      conversation
      set_active(ben, false)
      expect(sweep.size).to eq(1)

      set_active(ben, true)
      set_active(ben, false)

      expect(sweep).to be_empty
      expect(row(conversation, ada).alone_notified_at).to be_present
    end

    it 'marks and mails a conversation whose mark is set like any other: the mark decides nothing' do
      in_org { Conversation.where(id: conversation.id).update_all(frozen_at: Time.current) }
      set_active(ben, false)

      mails = sweep

      expect(mails.map { |mail| [mail[:user], named(mail)] }).to eq([[ada, [conversation.id]]])
      expect(row(conversation, ada).alone_notified_at).to be_present
    end
  end

  describe 'marked without a mail' do
    it 'where the person said "never" to the mail of the conversations' do
      conversation
      User.find(ada.id).notification_settings.store_conversation_mail!(User::NotificationSettings::CONVERSATION_MAIL_NEVER)
      end_membership(ben)

      expect(sweep).to be_empty
      expect(row(conversation, ada).alone_notified_at).to be_present
    end

    it 'where the person muted the conversation' do
      in_org do
        result = Actors::MuteConversation.call(conversation: Conversation.find(conversation.id), current_user: User.find(ada.id),
                                               muted: true)
        raise result.errors.to_s unless result.success?
      end
      end_membership(ben)

      expect(sweep).to be_empty
      expect(row(conversation, ada).alone_notified_at).to be_present
    end

    it 'where the person removed the last other one themselves' do
      in_org do
        result = Actors::RemoveConversationParticipant.call(conversation: Conversation.find(conversation.id), person: User.find(ben.id),
                                                            current_user: User.find(ada.id))
        raise result.errors.to_s unless result.success?
      end

      expect(sweep).to be_empty
      expect(row(conversation, ada).alone_notified_at).to be_present
    end

    it 'and with a mail where somebody else removed the last other one' do
      cara = member('Cara', 'Chefin')
      shared = conversation_with(ada, ben, cara, title: 'Zu dritt')
      in_org do
        result = Actors::RemoveConversationParticipant.call(conversation: Conversation.find(shared.id), person: User.find(ben.id),
                                                            current_user: User.find(cara.id))
        raise result.errors.to_s unless result.success?
      end
      end_membership(cara)

      mail = sweep.sole
      expect(mail[:user]).to eq(ada)
      expect(mail[:conversations].sole).to include('id' => shared.id, 'departed_id' => cara.id)
    end
  end

  # A deactivation and the end of an invitation's period write no entry: an older
  # departure is named, and an older removal of one's own keeps the mail back, only
  # where neither can have begun the spell (Conversation#departure_that_left_alone).
  describe 'whom the mail names' do
    let(:cem) { member('Cem', 'Gegangen') }

    def remove(person, conversation, by:)
      in_org do
        result = Actors::RemoveConversationParticipant.call(conversation: Conversation.find(conversation.id), person: User.find(person.id),
                                                            current_user: User.find(by.id))
        raise result.errors.to_s unless result.success?
      end
    end

    it 'names nobody where somebody was deactivated after another one left' do
      shared = conversation_with(ada, ben, cem, title: 'Zu dritt')
      end_membership(cem)
      expect(sweep).to be_empty

      travel(30.days) do
        set_active(ben, false)

        expect(sweep.sole[:conversations].sole).to include('id' => shared.id, 'people_ids' => [ben.id], 'departed_id' => nil)
      end
    end

    it 'mails a spell a deactivation began after the person removed somebody themselves' do
      shared = conversation_with(ada, ben, cem, title: 'Zu dritt')
      remove(cem, shared, by: ada)
      expect(sweep).to be_empty

      travel(30.days) do
        set_active(ben, false)

        expect(sweep.sole[:conversations].sole).to include('id' => shared.id, 'departed_id' => nil)
      end
    end

    it 'mails a spell the end of an invitation began that ran when the person removed the last other one' do
      shared = conversation_with(ada, cem, title: 'Mit Einladung')
      invite_into(shared, sent_at: 1.hour.ago)
      remove(cem, shared, by: ada)
      expect(sweep).to be_empty

      travel(Invitation::VALIDITY) do
        expect(sweep.sole[:conversations].sole).to include('id' => shared.id, 'departed_id' => nil)
      end
    end

    it 'mails a spell the end of an invitation began that was sent again after the person removed the last other one' do
      shared = conversation_with(ada, cem, title: 'Mit Einladung')
      link = invite_into(shared, sent_at: (Invitation::VALIDITY + 1.hour).ago)
      remove(cem, shared, by: ada)
      expect(sweep).to be_empty
      expect(row(shared, ada).alone_notified_at).to be_present

      travel(1.hour) do
        in_org do
          result = Actors::ResendConversationInvitation.call(conversation: Conversation.find(shared.id), invitation_id: link.invitation_id,
                                                             current_user: User.find(ada.id))
          raise result.errors.to_s unless result.success?
        end
        expect(sweep).to be_empty
        expect(row(shared, ada).alone_notified_at).to be_nil
      end

      travel(Invitation::VALIDITY + 2.hours) do
        expect(sweep.sole[:conversations].sole).to include('id' => shared.id, 'departed_id' => nil)
      end
    end

    # The one who removed the last other one is gone without an entry (an erased
    # account, whose row the run ends first): the removal is the newest entry, and
    # not the person's own. The mail names who was removed, not who removed.
    it 'mails where the newest entry is a removal by somebody else' do
      shared = conversation_with(ada, ben, cem, title: 'Zu dritt')
      remove(ben, shared, by: cem)
      expect(sweep).to be_empty
      Membership.where(user_id: cem.id, organisation_id: organisation.id).delete_all
      User.where(id: cem.id).update_all(deleted_at: Time.current)

      expect(sweep.sole[:conversations].sole).to include('id' => shared.id, 'departed_id' => ben.id)
    end

    # Whoever accepted it joined, and left again within its period: its row stays,
    # and waits for nobody.
    it 'mails where the invitation into it was accepted' do
      waiting = conversation_with(ada, title: 'Angenommen')
      invite_into(waiting, sent_at: 1.hour.ago).invitation.update_column(:accepted_at, 10.minutes.ago)

      expect(sweep.sole[:conversations].sole).to include('id' => waiting.id, 'departed_id' => nil)
    end
  end

  describe 'the organisations' do
    let(:south) { create(:organisation, name: 'Sued AG') }

    it 'looks at no organisation in which conversations are off' do
      eva = member('Eva', 'Ende', south)
      ActsAsTenant.with_tenant(south) { create(:membership, user: ada, organisation: south, role: create(:role, organisation: south)) }
      off = conversation_with(ada, eva, org: south)
      set_active(eva, false, south)

      expect(sweep).to be_empty
      expect(row(off, ada).alone_notified_at).to be_nil
    end

    it 'names every conversation of one organisation in one mail, one mail per organisation' do
      south.update!(conversations_enabled: true)
      cara = member('Cara', 'Chefin')
      second = conversation_with(ada, cara, title: 'Zweite')
      conversation
      eva = member('Eva', 'Ende', south)
      ActsAsTenant.with_tenant(south) { create(:membership, user: ada, organisation: south, role: create(:role, organisation: south)) }
      third = conversation_with(ada, eva, org: south)
      end_membership(ben)
      end_membership(cara)
      set_active(eva, false, south)

      mails = sweep.sort_by { |mail| mail[:organisation].name }

      expect(mails.map { |mail| [mail[:user], mail[:organisation]] }).to eq([[ada, organisation], [ada, south]])
      expect(named(mails.first)).to eq([conversation.id, second.id].sort)
      expect(named(mails.last)).to eq([third.id])
    end
  end

  describe 'the messages nobody else read' do
    def write_as(user, body) = in_org { create(:conversation_post, conversation: Conversation.find(conversation.id), user: user, body: body) }

    describe 'with deactivated rows beside the departed one' do
      let(:cara) { member('Cara', 'Chefin') }
      let(:dora) { member('Dora', 'Dritte') }
      let(:conversation) { conversation_with(ada, ben, cara, dora, title: 'Zu viert') }

      it 'counts the person\'s own messages behind the furthest mark, and nothing else' do
        first = write_as(ada, 'Eins')
        write_as(ben, 'Zwei, von Ben')
        third = write_as(ada, 'Drei')
        write_as(ada, 'Vier')
        in_org do
          row(conversation, ben).update_columns(last_read_position: first.position)
          row(conversation, cara).update_columns(last_read_position: third.position)
          row(conversation, dora).update_columns(last_read_position: first.position)
        end
        end_membership(ben)
        set_active(cara, false)
        set_active(dora, false)

        # Ben's mark went into the conversation (read_by_departed_position, position 1),
        # Cara's row stands deactivated at 3 and Dora's at 1: only "Vier" is behind the
        # furthest. Ben's message and the entry of his departure are no messages of Ada's.
        expect(in_org { Conversation.find(conversation.id).read_by_departed_position }).to eq(first.position)
        expect(sweep.sole[:conversations].sole['unread']).to eq(1)
      end
    end

    it 'counts against the departed mark alone where nobody else has a row' do
      first = write_as(ada, 'Eins')
      write_as(ada, 'Zwei')
      write_as(ada, 'Drei')
      in_org { row(conversation, ben).update_columns(last_read_position: first.position) }
      end_membership(ben)

      expect(sweep.sole[:conversations].sole['unread']).to eq(2)
    end

    it "counts neither the others' messages nor an entry the person wrote" do
      first = write_as(ada, 'Eins')
      in_org { row(conversation, ben).update_columns(last_read_position: first.position) }
      write_as(ben, 'Von Ben, hinter seiner Marke')
      in_org { create(:conversation_post, :system, conversation: Conversation.find(conversation.id), user: ada, subject_user: ben) }
      write_as(ada, 'Zwei')
      end_membership(ben)

      # Behind the departed mark (position 1) stand Ben's message, an entry Ada
      # wrote and one message of hers: only that message counts.
      expect(sweep.sole[:conversations].sole['unread']).to eq(1)
    end
  end

  describe 'participations whose membership is gone' do
    it 'ends them with the entry of the end of a membership, also where conversations are off' do
      south = create(:organisation, name: 'Sued AG')
      eva = member('Eva', 'Ende', south)
      ActsAsTenant.with_tenant(south) { create(:membership, user: ada, organisation: south, role: create(:role, organisation: south)) }
      off = conversation_with(ada, eva, org: south)
      Membership.where(user_id: eva.id, organisation_id: south.id).delete_all

      expect(sweep).to be_empty

      expect(row(off, eva)).to be_nil
      entry = ActsAsTenant.with_tenant(south) { ConversationPost.where(conversation_id: off.id, kind: 'system').sole }
      expect(entry).to have_attributes(system_event: ConversationParticipationRelease::SYSTEM_EVENT, user_id: eva.id,
                                       subject_user_id: eva.id)
      expect(Conversations::LiveSignal).to have_received(:call).with(hash_including(conversation_id: off.id))
    end

    it 'leaves the participations of somebody who is a member again' do
      conversation
      set_active(ben, false)

      sweep

      expect(row(conversation, ben)).to be_present
    end

    # A deactivated member keeps the membership row: the deactivation ends nothing,
    # and the read of the leftovers does not even hand the pair on.
    it 'ends nothing for a deactivation, and hands the pair on to no step' do
      conversation
      set_active(ben, false)

      expect(ConversationLeftovers.owners(limit: 10)).to be_empty
      sweep

      expect(row(conversation, ben)).to be_present
      expect(in_org { ConversationPost.where(conversation_id: conversation.id, kind: 'system') }).to be_empty
    end

    # Between the read of the pairs and the lock somebody can become a member again
    # and take part anew: asked again under the lock of the account, the pair is left.
    it 'asks the membership again under the lock of the account' do
      conversation
      allow(ConversationLeftovers).to receive(:owners).and_return([[organisation, ben.id]])
      allow(PersonalDataErasure).to receive(:lock_account).and_call_original

      sweep

      expect(PersonalDataErasure).to have_received(:lock_account).with(ben.id, shared: true)
      expect(row(conversation, ben)).to be_present
      expect(in_org { ConversationPost.where(conversation_id: conversation.id, kind: 'system') }).to be_empty
    end

    it 'ends those of an erased account without an entry, and tells the one who is left that nobody reads' do
      conversation
      Membership.where(user_id: ben.id, organisation_id: organisation.id).delete_all
      User.where(id: ben.id).update_all(deleted_at: Time.current)

      mail = sweep.sole

      expect(row(conversation, ben)).to be_nil
      expect(in_org { ConversationPost.where(conversation_id: conversation.id, kind: 'system') }).to be_empty
      expect(mail[:user]).to eq(ada)
      expect(mail[:conversations].sole).to include('id' => conversation.id, 'departed_id' => nil)
    end

    it 'mails no erased account' do
      conversation
      User.where(id: ada.id).update_all(deleted_at: Time.current)
      set_active(ben, false)

      expect(sweep).to be_empty
      expect(row(conversation, ada).alone_notified_at).to be_nil
    end
  end

  # The mark frozen_at says since when nobody reads a conversation. The job is its one
  # writer; nothing decides anything by it (the examples of the doors say so).
  # A delete takes the participant rows with the conversation, marks and all: a
  # run after it has nothing of it to read, before or after it mailed about it.
  describe 'after a delete' do
    let(:dora) { member('Dora', 'Dabei') }
    let(:eva) { member('Eva', 'Einzeln') }

    def delete_as(person, conversation)
      in_org do
        Actors::DestroyConversation.call(conversation: Conversation.find(conversation.id), current_user: User.find(person.id))
      end
    end

    it 'raises nothing and names nothing of the deleted conversation, beside one in the same state it mails about' do
      gone = conversation_with(ada, ben, title: 'Weg')
      kept = conversation_with(dora, eva, title: 'Bleibt')
      [ben, eva].each { |other| set_active(other, false) }
      expect(delete_as(ada, gone)).to be_success

      mails = nil
      expect { mails = sweep }.not_to raise_error
      expect(mails.map { |mail| [mail[:user], named(mail)] }).to eq([[dora, [kept.id]]])
      expect(row(kept, dora).alone_notified_at).to be_present

      expect(delete_as(dora, kept)).to be_success
      expect { mails = sweep }.not_to raise_error
      expect(mails).to be_empty
      expect([row(gone, ada), row(kept, dora)]).to eq([nil, nil])
    end
  end

  describe 'the mark of a conversation nobody reads' do
    def frozen_at(conversation) = ActsAsTenant.without_tenant { Conversation.find(conversation.id).frozen_at }

    def write(conversation, author, body)
      in_org do
        result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id),
                                                 params: { body: body }, current_user: User.find(author.id))
        raise result.errors.to_s unless result.success?
      end
    end

    it 'marks with the time of the run where nobody reads, by each way the last reader went, and not where one person reads' do
      removed = conversation_with(ada, title: 'Entfernt')
      deactivated = conversation_with(ben, title: 'Gesperrt')
      cara = member('Cara', 'Chefin')
      erased = conversation_with(cara, title: 'Geloescht')
      dora = member('Dora', 'Dabei')
      waiting = conversation_with(dora, title: 'Warte')
      invite_into(waiting, sent_at: 1.hour.ago, by: dora)
      eva = member('Eva', 'Einzeln')
      read = conversation_with(eva, title: 'Gelesen')
      end_membership(ada)
      set_active(ben, false)
      User.where(id: cara.id).update_all(deleted_at: Time.current)
      set_active(dora, false)

      freeze_time do
        sweep
        expect([removed, deactivated, erased, waiting, read].map { |each| frozen_at(each) })
          .to eq([Time.current, Time.current, Time.current, Time.current, nil])
      end
    end

    it 'marks no conversation one person reads, alone or not' do
      conversation
      alone = conversation_with(ada, title: 'Allein')

      sweep

      expect([frozen_at(conversation), frozen_at(alone)]).to eq([nil, nil])
    end

    # The leftovers end first: a conversation whose last row was a leftover is marked
    # in the same run. The spells come after the marks.
    it 'runs after the leftovers and before the spells' do
      left = conversation_with(ben, title: 'Rest')
      conversation
      Membership.where(user_id: ben.id, organisation_id: organisation.id).delete_all

      statements = capture_sql { sweep }

      expect(frozen_at(left)).to be_present
      expect(row(conversation, ada).alone_notified_at).to be_present
      ended = statements.index { |sql| sql.match?(/\ADELETE FROM "conversation_participants"/) }
      marked = statements.index { |sql| sql.match?(/\AUPDATE "conversations" SET "frozen_at"/) }
      spell = statements.index { |sql| sql.match?(/\AUPDATE "conversation_participants" SET "alone_notified_at"/) }
      expect([ended, marked, spell]).to all(be_an(Integer)), statements.join("\n")
      expect(ended).to be < marked
      expect(marked).to be < spell
    end

    it 'marks a conversation whose only hope is a running invitation, and clears it at the run after the acceptance' do
      waiting = conversation_with(ada, title: 'Warte')
      invitation = invite_into(waiting, sent_at: 1.hour.ago).invitation
      end_membership(ada)

      sweep
      expect(frozen_at(waiting)).to be_present

      newcomer = create(:user, first_name: 'Neu', last_name: 'Gast', email: 'neu@example.com')
      in_org { create(:membership, user: newcomer, organisation: organisation, role: create(:role, organisation: organisation), active: true) }
      in_org { create(:conversation_participant, conversation: Conversation.find(waiting.id), user: newcomer) }
      invitation.update_columns(accepted_at: Time.current)

      sweep
      expect(frozen_at(waiting)).to be_nil
    end

    it 'takes the mark away once somebody reads again, and keeps the time of a mark that stands' do
      conversation
      set_active(ada, false)
      set_active(ben, false)
      first = 2.hours.ago.change(usec: 0)
      travel_to(first) { sweep }
      expect(frozen_at(conversation)).to eq(first)

      sweep
      expect(frozen_at(conversation)).to eq(first)

      set_active(ben, true)
      sweep
      expect(frozen_at(conversation)).to be_nil
    end

    it 'moves neither last_post_at nor updated_at' do
      write(conversation, ada, 'Hallo Ben.')
      stored = -> { ActsAsTenant.without_tenant { Conversation.find(conversation.id).attributes.slice('updated_at', 'last_post_at') } }
      before = stored.call
      set_active(ada, false)
      set_active(ben, false)

      travel(1.day) { sweep }
      expect(frozen_at(conversation)).to be_present
      expect(stored.call).to eq(before)

      set_active(ben, true)
      travel(2.days) { sweep }
      expect(frozen_at(conversation)).to be_nil
      expect(stored.call).to eq(before)
    end

    it 'asks no switch: marks and clears where conversations are off' do
      south = create(:organisation, name: 'Sued AG')
      eva = member('Eva', 'Ende', south)
      off = conversation_with(eva, org: south)
      set_active(eva, false, south)

      sweep
      expect(frozen_at(off)).to be_present

      set_active(eva, true, south)
      sweep
      expect(frozen_at(off)).to be_nil
    end

    it 'marks at most BATCH conversations a run, and the rest at the next; and clears at most BATCH' do
      stub_const("#{described_class}::BATCH", 2)
      three = Array.new(3) { |i| conversation_with(ada, title: "Nr. #{i}") }.sort_by(&:id)
      set_active(ada, false)

      sweep
      expect(three.map { |each| frozen_at(each).present? }).to eq([true, true, false])
      sweep
      expect(three.map { |each| frozen_at(each).present? }).to all(be(true))

      set_active(ada, true)
      sweep
      expect(three.map { |each| frozen_at(each).present? }).to eq([false, false, true])
      sweep
      expect(three.map { |each| frozen_at(each) }).to all(be_nil)
    end

    it 'reports a conversation that fails and marks the next one' do
      first, second = Array.new(2) { |i| conversation_with(ada, title: "Nr. #{i}") }.sort_by(&:id)
      set_active(ada, false)
      allow(Rails.error).to receive(:report)
      allow(ConversationFrozenMarks).to receive(:mark!).and_wrap_original do |original, conversation, **options|
        raise ActiveRecord::StatementInvalid, 'the first one fails' if conversation.id == first.id

        original.call(conversation, **options)
      end
      loud = Rails.application.config.x.actors.reraise_unexpected
      begin
        Rails.application.config.x.actors.reraise_unexpected = false
        sweep
      ensure
        Rails.application.config.x.actors.reraise_unexpected = loud
      end

      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(ActiveRecord::StatementInvalid),
              hash_including(source: 'conversations.alone_sweep_job', context: { conversation_id: first.id }))
      expect([frozen_at(first), frozen_at(second)].map(&:present?)).to eq([false, true])
    end

    it 'reports a conversation whose mark fails to go and clears the next one' do
      first, second = Array.new(2) { |i| conversation_with(ada, title: "Nr. #{i}") }.sort_by(&:id)
      set_active(ada, false)
      sweep
      set_active(ada, true)
      allow(Rails.error).to receive(:report)
      allow(ConversationFrozenMarks).to receive(:clear!).and_wrap_original do |original, conversation|
        raise ActiveRecord::StatementInvalid, 'the first one fails' if conversation.id == first.id

        original.call(conversation)
      end
      loud = Rails.application.config.x.actors.reraise_unexpected
      begin
        Rails.application.config.x.actors.reraise_unexpected = false
        sweep
      ensure
        Rails.application.config.x.actors.reraise_unexpected = loud
      end

      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(ActiveRecord::StatementInvalid),
              hash_including(source: 'conversations.alone_sweep_job', context: { conversation_id: first.id }))
      expect([frozen_at(first), frozen_at(second)].map(&:present?)).to eq([true, false])
    end

    # Nothing deletes a conversation by itself: no period, no job. A year after the
    # last reader went, every recurring job of the conversations has run, and the
    # conversation is there with its messages and their text.
    it 'keeps a conversation nobody has read for a year, with its posts and their rich text' do
      write(conversation, ada, 'Hallo Ben.')
      write(conversation, ben, 'Hallo Ada.')
      end_membership(ada)
      set_active(ben, false)
      post_ids = ActsAsTenant.without_tenant { ConversationPost.where(conversation_id: conversation.id).ids }
      texts = ActionText::RichText.where(record_type: 'ConversationPost', record_id: post_ids)
      expect(texts.count).to eq(2)

      travel(1.year) do
        [Conversations::MailSweepJob, described_class].each do |job|
          ActsAsTenant.current_tenant = nil
          job.perform_now
        end
        sweep
      end

      expect(ActsAsTenant.without_tenant { Conversation.exists?(conversation.id) }).to be(true)
      expect(ActsAsTenant.without_tenant { ConversationPost.where(conversation_id: conversation.id).ids }).to match_array(post_ids)
      expect(texts.map { |text| text.body.to_plain_text }).to contain_exactly('Hallo Ben.', 'Hallo Ada.')
      expect(frozen_at(conversation)).to be_present
    end
  end

  describe 'what fails' do
    it 'reports an enqueue that fails and keeps the mark, so the next run sends nothing' do
      conversation
      end_membership(ben)
      allow(Rails.error).to receive(:report)
      message = instance_double(ActionMailer::MessageDelivery)
      allow(message).to receive(:deliver_later).and_raise(ActiveJob::EnqueueError)
      mailer = double('mailer', left_alone: message)
      allow(ConversationMailer).to receive(:with).and_return(mailer)

      expect(sweep).to be_empty

      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(ActiveJob::EnqueueError), hash_including(source: 'conversations.alone_sweep_job'))
      expect(row(conversation, ada).alone_notified_at).to be_present
      expect(sweep).to be_empty
    end

    # A mail enqueued inside the transaction of the marks would stay in the queue when
    # that transaction rolled back, and the next run would send a second one.
    it 'enqueues the mail once the marks are written, outside their transaction' do
      conversation
      end_membership(ben)
      outside = ApplicationRecord.connection.open_transactions
      depth = nil
      allow(ConversationMailer).to receive(:with).and_wrap_original do |original, *arguments, **options|
        depth = ApplicationRecord.connection.open_transactions
        original.call(*arguments, **options)
      end

      expect(sweep.size).to eq(1)
      expect(depth).to eq(outside)
    end

    # The conversations of one person are marked in one transaction: one that fails
    # takes the marks of the others back, so no conversation is marked without its
    # mail, and the next run names them all.
    it 'marks none of the conversations of a person where one of them fails, and the next run mails them all' do
      first, second = [conversation_with(ada, ben, title: 'Eins'), conversation_with(ada, ben, title: 'Zwei')].sort_by(&:id)
      end_membership(ben)
      allow(Rails.error).to receive(:report)
      allow(ConversationAloneSpells).to receive(:mark!).and_wrap_original do |original, row|
        raise ActiveRecord::StatementInvalid, 'the second one fails' if row.conversation_id == second.id

        original.call(row)
      end
      loud = Rails.application.config.x.actors.reraise_unexpected
      begin
        Rails.application.config.x.actors.reraise_unexpected = false
        expect(sweep).to be_empty
      ensure
        Rails.application.config.x.actors.reraise_unexpected = loud
      end

      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(ActiveRecord::StatementInvalid), hash_including(source: 'conversations.alone_sweep_job'))
      expect([row(first, ada), row(second, ada)].map(&:alone_notified_at)).to eq([nil, nil])

      allow(ConversationAloneSpells).to receive(:mark!).and_call_original
      expect(named(sweep.sole)).to eq([first.id, second.id])
    end
  end

  # The reads only narrow; the job decides under the lock. A row they hand on wrongly is
  # handed on at every run and takes the place of another in the batch.
  describe 'the narrowing' do
    def begun = ActsAsTenant.without_tenant { ConversationAloneSpells.begun(organisation_ids: [organisation.id], limit: 10) }

    it 'hands on no row of somebody who does not read the conversation' do
      pair = conversation_with(ben, member('Cara', 'Chefin'), title: 'Beide weg')
      ActsAsTenant.without_tenant { ConversationParticipant.where(conversation_id: pair.id).find_each { |each| set_active(each.user, false) } }

      expect(begun).to be_empty
    end

    it 'hands on the row of a conversation whose mark is set, as without it' do
      conversation
      set_active(ben, false)
      expect(begun.map(&:user_id)).to eq([ada.id])

      in_org { Conversation.find(conversation.id).update_column(:frozen_at, Time.current) }

      expect(begun.map(&:user_id)).to eq([ada.id])
    end

    it 'keeps the mark of a row it was handed that is alone again under the lock' do
      conversation
      set_active(ben, false)
      sweep
      marked = row(conversation, ada)

      cleared = in_org { ApplicationRecord.transaction { ConversationAloneSpells.clear!(marked) } }

      expect(cleared).to be(false)
      expect(row(conversation, ada).alone_notified_at).to be_present
    end

    # An invitation sent for another conversation moves its own sent_at along, not the
    # period here: a row it takes for company here would never be handed on.
    it 'hands on the row of somebody whose invitation ended here and runs in another conversation' do
      here = conversation_with(ada, title: 'Hier')
      there = conversation_with(ada, ben, title: 'Dort')
      link = invite_into(here, sent_at: Time.current)
      expect(sweep).to be_empty

      travel(Invitation::VALIDITY - 1.day) do
        in_org do
          create(:conversation_invitation, conversation: there, invitation: link.invitation, sent_at: Time.current, added_by: ada)
          link.invitation.update_columns(sent_at: Time.current)
        end
      end

      travel(Invitation::VALIDITY + 1.hour) do
        expect(in_org { Conversation.find(here.id).state_for(User.find(ada.id)) }).to eq(Conversation::STATE_ALONE)
        expect(begun.map(&:conversation_id)).to eq([here.id])
        expect(named(sweep.sole)).to eq([here.id])
      end
    end
  end

  describe 'the locks' do
    it 'locks the conversation before the participant row, and asks the row again under both' do
      conversation
      end_membership(ben)

      statements = capture_sql { sweep }

      locks = statements.grep(/FOR NO KEY UPDATE/)
      conversation_lock = locks.index { |sql| sql.include?('FROM "conversations"') }
      row_lock = locks.index { |sql| sql.include?('FROM "conversation_participants"') }
      expect([conversation_lock, row_lock]).to all(be_an(Integer)), locks.join("\n")
      expect(conversation_lock).to be < row_lock
      marked = statements.index { |sql| sql.match?(/\AUPDATE "conversation_participants" SET "alone_notified_at"/) }
      expect(marked).to be > statements.index(locks[row_lock])
    end
  end

  # A run that finds nobody alone reads the same few statements whatever the number of
  # conversations: the narrowing is SQL, and a row is only looked at on its own once it
  # is a candidate.
  describe 'the statements of a run' do
    def statements_of_a_run = capture_sql { sweep }.size

    it 'stays the same for any number of conversations nobody is alone in' do
      conversation
      few = statements_of_a_run

      cara = member('Cara', 'Chefin')
      3.times { |i| conversation_with(ada, cara, title: "Nr. #{i}") }

      expect(statements_of_a_run).to eq(few)
    end

    it 'grows by the same number for every person alone' do
      conversation
      runs = [1, 2, 3].map do |count|
        others = Array.new(count) { |i| member("Ohne#{count}#{i}", 'Leser') }
        alone = Array.new(count) { |i| member("Allein#{count}#{i}", 'Autorin') }
        alone.zip(others).each { |one, other| conversation_with(one, other) }
        others.each { |other| set_active(other, false) }
        capture_sql { sweep }.size
      end

      expect(runs[2] - runs[1]).to eq(runs[1] - runs[0])
    end

    # A deactivated member keeps their row: the mail names the people by id and loads
    # no account of theirs.
    it 'stays the same for any number of deactivated rows beside one person alone' do
      runs = [1, 4].map do |count|
        alone = member("Allein#{count}", 'Autorin')
        others = Array.new(count) { |i| member("Weg#{count}#{i}", 'Leser') }
        conversation_with(alone, *others)
        others.each { |other| set_active(other, false) }
        capture_sql { sweep }.size
      end

      expect(runs[1]).to eq(runs[0])
    end
  end
end
