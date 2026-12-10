# frozen_string_literal: true

require 'rails_helper'

# What:  an inbox row about a conversation is listed, counted and opened only
#        while its recipient reads the conversation: a participant row AND an
#        active membership in the conversation's organisation
#        (Conversation.visible_to). Every surface asks Notification.readable,
#        so one term there closes all of them: the inbox list and its policy
#        (a kept id, a direct link), every counter, the inbox above the
#        organisations, and the token inbox (REST and MCP).
# Why:   the row names no project, and until this change a row without a
#        project passed as a system message. Somebody who had left a
#        conversation, or whose membership was deactivated, kept the row: its
#        count, its actor and its times. No right on the conversation's project
#        and no admin role may open it either: the project is a label.
# How:   one conversation, one row per person, the people side by side. Each
#        surface answers "does this person get this row", and every person is
#        asked at every surface.
# Every place that lists, counts or opens a row, each answering whether the
# person gets THIS row. Run inside an example (instance_exec), so the lets
# and helpers of the spec are at hand. A new reader of notifications belongs
# here.
module ConversationRowSurfaces
  ALL = {
    'the rule (Notification.accessible_for)' => lambda { |user, row|
      in_org { Notification.where(recipient: user).accessible_for(user, organisation).exists?(id: row.id) }
    },
    'the unread count of the badge (User#unread_notifications_count)' => lambda { |user, _row|
      in_org { user.unread_notifications_count(organisation) } == 1
    },
    'the unread rule (Notification.inbox_unread)' => lambda { |user, row|
      in_org { Notification.inbox_unread(user, organisation).exists?(id: row.id) }
    },
    'the dot on the organisation switcher (Notifications::UnreadSignals)' => lambda { |user, _row|
      Notifications::UnreadSignals.counts_for(user, except: nil).fetch(organisation.id, 0) == 1
    },
    'the cockpit tile (Dashboard::CrossOrgActionSummary)' => lambda { |user, _row|
      Dashboard::CrossOrgActionSummary.new(user: user, importance: 'all').unread_counts.fetch(organisation.id, 0) == 1
    },
    'the list of the inbox (policy scope)' => lambda { |user, row|
      in_org { Pundit.policy_scope!(user, Notification).exists?(id: row.id) }
    },
    'a kept id or a direct link (NotificationPolicy#show?, #open?)' => lambda { |user, row|
      in_org { %i[show? open? mark_read? archive?].map { |ask| Pundit.policy!(user, row).public_send(ask) } }
        .then { |answers| answers.uniq.size == 1 ? answers.first : raise("the policy disagrees with itself: #{answers}") }
    },
    'the bottom bar of a phone (NeoMobileNavComponent)' => lambda { |user, _row|
      in_org { NeoMobileNavComponent.new(user: user, organisation: organisation).send(:unread_count) } == 1
    },
    'the overview: the latest rows (Overview::RecentNotificationsComponent)' => lambda { |user, row|
      in_org do
        Overview::RecentNotificationsComponent.new(user: user, organisation: organisation, briefing: nil)
                                              .send(:notifications).map(&:id).include?(row.id)
      end
    },
    "the mail's last check (EmailDeliveryJob#deliverable_to_recipient?)" => lambda { |_user, row|
      in_org { EmailDeliveryJob.new.send(:deliverable_to_recipient?, row) }
    },
    'the rows a bundle changes (Notifications::SubjectBundle)' => lambda { |user, row|
      in_org { Notifications::SubjectBundle.visible(user: user, organisation: organisation).exists?(id: row.id) }
    },
    'the token inbox, list (Notifications::InboxQuery.call)' => lambda { |user, row|
      Notifications::InboxQuery.call(user: user, reach: all_projects_token(user).reach, status: 'all').rows.map(&:id)
                               .include?(row.id)
    },
    'the token inbox, unread_total and by_organisation' => lambda { |user, _row|
      page = Notifications::InboxQuery.call(user: user, reach: all_projects_token(user).reach, status: 'all')
      [page.unread_total, page.by_organisation.sum { |entry| entry[:unread] }].then do |total, by_organisation|
        raise "two totals: #{total} and #{by_organisation}" unless total == by_organisation

        total == 1
      end
    },
    'a row action through a token (Notifications::InboxQuery.relation)' => lambda { |user, row|
      ActsAsTenant.without_tenant do
        Notifications::InboxQuery.relation(user: user, reach: all_projects_token(user).reach, status: 'all',
                                           include_archived: true).exists?(id: row.id)
      end
    },
    'the inbox above the organisations, list (Notifications::InboxQuery.reading)' => lambda { |user, row|
      Notifications::InboxQuery.reading(user: user, reach: PersonalAccessToken::Reach.for_person(user)) do |rows, _counts|
        rows.exists?(id: row.id)
      end
    },
    'the inbox above the organisations, counts' => lambda { |user, _row|
      Notifications::InboxQuery.reading(user: user, reach: PersonalAccessToken::Reach.for_person(user)) do |_rows, counts|
        counts.sum { |entry| entry[:unread] } == 1
      end
    },
    'the inbox above the organisations, a row action (Notifications::InboxQuery.row)' => lambda { |user, row|
      Notifications::InboxQuery.row(user: user, reach: PersonalAccessToken::Reach.for_person(user), id: row.id).present?
    }
  }.freeze

  # The surfaces that read an e-mail row about a conversation at all, while its
  # reader reads the conversation. The others list and count in-app rows only.
  EMAIL_ROW_READERS = [
    'the rule (Notification.accessible_for)',
    'the list of the inbox (policy scope)',
    'a kept id or a direct link (NotificationPolicy#show?, #open?)',
    "the mail's last check (EmailDeliveryJob#deliverable_to_recipient?)",
    'the rows a bundle changes (Notifications::SubjectBundle)'
  ].freeze
end

RSpec.describe 'Inbox rows about a conversation by the read rule of the conversation', :ci_guard do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:other_organisation) { create(:organisation, name: 'Süd GmbH') }
  let(:author) { create(:user) }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch Nord') } }
  let(:conversation) do
    in_org { create(:conversation, organisation: organisation, creator: author, project: project, title: 'Budget Nord') }
  end
  let(:post) do
    in_org do
      create(:conversation_post, conversation: conversation, organisation: organisation, user: author,
                                 body: 'Vertraulich: das Angebot liegt bei 40.000 Euro.')
    end
  end

  # Somebody who takes part and is an active member.
  let(:participant) { member(participates: true) }
  # Reads and writes everything in the project the conversation is labelled
  # with, and does not take part.
  let(:project_member) do
    member(participates: false).tap do |user|
      in_org do
        create(:project_permission, user: user, project: project, tickets_access: 'read_write',
                                    notes_access: 'read_write', documents_access: 'read_write')
      end
    end
  end
  # An admin of the account who does not take part.
  let(:admin) { member(participates: false, role: in_org { create(:role, title: 'account_admin', organisation: organisation) }) }
  # Took part once: the participant row is gone.
  let(:removed) do
    member(participates: true).tap do |user|
      in_org { ConversationParticipant.where(conversation: conversation, user_id: user.id).delete_all }
    end
  end
  # Still has the participant row; the membership is deactivated.
  let(:deactivated) do
    member(participates: true).tap do |user|
      Membership.where(user_id: user.id, organisation_id: organisation.id).update_all(active: false)
    end
  end

  before { in_org { create(:membership, user: author, organisation: organisation, active: true) } }

  after { ActsAsTenant.current_tenant = nil }

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def member(participates:, role: nil)
    user = create(:user)
    in_org do
      create(:membership, user: user, organisation: organisation, role: role || create(:role, organisation: organisation),
                          active: true)
      create(:conversation_participant, conversation: conversation, organisation: organisation, user: user) if participates
    end
    user
  end

  # The row the notifier writes for one recipient: no project, ids only.
  def row_for(user, about: conversation, org: organisation, state: 'queued', channel: 'in_app')
    in_org(org) do
      Notification.create!(
        organisation: org, recipient: user, actor: author, notifiable: about, project: nil,
        event_type: 'conversation_posted', channel: channel, priority: 'normal', score: 30, state: state,
        group_count: 1, first_event_at: post.created_at, happened_at: post.created_at, last_event_at: post.created_at,
        payload: { 'first_post_id' => post.id, 'last_post_id' => post.id, 'post_ids' => [post.id],
                   'actor_ids' => [author.id] },
        group_key: "conversation:#{about.id}", dedupe_fingerprint: SecureRandom.hex(16)
      )
    end
  end

  def all_projects_token(user)
    create(:personal_access_token, user: user, organisations: [organisation])
  end

  def reads?(surface, user, row)
    Current.reset
    Prosopite.pause { instance_exec(user, row, &ConversationRowSurfaces::ALL.fetch(surface)) }
  end

  ConversationRowSurfaces::ALL.each_key do |surface|
    describe surface do
      it 'gives the row to an active member who takes part' do
        expect(reads?(surface, participant, row_for(participant))).to be true
      end

      it 'gives nothing to a member with every right on the labelled project who does not take part' do
        expect(reads?(surface, project_member, row_for(project_member))).to be false
      end

      it 'gives nothing to an account admin who does not take part' do
        expect(reads?(surface, admin, row_for(admin))).to be false
      end

      it 'gives nothing to somebody whose participation was removed, and the row back when they take part again' do
        row = row_for(removed)
        expect(reads?(surface, removed, row)).to be false

        in_org { create(:conversation_participant, conversation: conversation, organisation: organisation, user: removed) }
        expect(reads?(surface, removed, row)).to be true
      end

      it 'gives nothing to a deactivated member' do
        expect(reads?(surface, deactivated, row_for(deactivated))).to be false
      end

      it 'gives nothing once the conversation is deleted' do
        row = row_for(participant)
        expect(reads?(surface, participant, row)).to be true

        in_org { conversation.destroy! }
        expect(reads?(surface, participant, row)).to be false
      end

      # The delete keeps an e-mail row that has its mail log (the log is how a later
      # bounce finds its person). No surface reads it then; those that read an
      # e-mail row at all read it before.
      it 'gives nothing for the e-mail row the delete kept with its log' do
        row = row_for(participant, channel: 'email')
        in_org { create(:email_log, organisation: organisation, notification: row) }
        read_before = reads?(surface, participant, row)

        in_org { conversation.destroy! }
        expect(in_org { Notification.where(id: row.id) }).to exist
        expect(reads?(surface, participant, row)).to be false
        expect(read_before).to be(ConversationRowSurfaces::EMAIL_ROW_READERS.include?(surface))
      end

      # The row stands in this organisation and names a conversation of
      # another one, where the person takes part and is an active member: the
      # conversation is read in its own organisation, never through this one.
      it 'gives nothing for a conversation of another organisation' do
        foreign = in_org(other_organisation) do
          create(:membership, user: participant, organisation: other_organisation, active: true)
          create(:conversation, organisation: other_organisation, creator: participant).tap do |conversation|
            create(:conversation_participant, conversation: conversation, organisation: other_organisation,
                                              user: participant)
          end
        end

        expect(reads?(surface, participant, row_for(participant, about: foreign))).to be false
      end
    end
  end

  # The rule is asked under the tenant of the organisation, from inside
  # without_tenant (the token inbox and the inbox above the organisations), and
  # for one organisation while the tenant is another one. The conversation
  # term names its organisation itself and answers the same in each.
  describe 'the tenant the rule is asked in' do
    # The row is named outside any tenant, so only the rule's own terms decide.
    def readable_in(user, row, &frame)
      Current.reset
      rows = ActsAsTenant.without_tenant { Notification.where(id: row.id) }
      Prosopite.pause { frame.call(-> { Notification.readable(rows, user, organisation).exists? }) }
    end

    it 'answers the same under the tenant of the organisation, without a tenant and under another tenant' do
      mine = row_for(participant)
      left = row_for(removed)
      other_organisation # created outside the frames below

      frames = {
        own: ->(ask) { ActsAsTenant.with_tenant(organisation, &ask) },
        without: ->(ask) { ActsAsTenant.without_tenant(&ask) },
        other: ->(ask) { ActsAsTenant.with_tenant(other_organisation, &ask) },
        other_inside_without: ->(ask) { ActsAsTenant.without_tenant { ActsAsTenant.with_tenant(other_organisation, &ask) } }
      }

      expect(frames.transform_values { |frame| readable_in(participant, mine, &frame) })
        .to eq(own: true, without: true, other: true, other_inside_without: true)
      expect(frames.transform_values { |frame| readable_in(removed, left, &frame) })
        .to eq(own: false, without: false, other: false, other_inside_without: false)
    end

    it 'answers no conversation row for no organisation' do
      mine = row_for(participant)

      answer = Prosopite.pause do
        ActsAsTenant.without_tenant { Notification.readable(Notification.where(id: mine.id), participant, nil).exists? }
      end

      expect(answer).to be false
    end
  end

  # User#unread_notifications_count takes one organisation and no other call.
  # Without one it once counted outside the rule (a bare count of unread rows,
  # for every type), the row of somebody who left included. Every caller names
  # the organisation; this reads the call sites under app/, so a call without
  # one is red here before it raises on a page.
  describe 'the count without an organisation' do
    # `receiver.unread_notifications_count(...)` outside comments. The briefing
    # has a method of the same name that takes nothing and names its
    # organisation itself (Dashboard::DailyBriefing).
    def calls
      pattern = /(?<receiver>[\w@]+)&?\.unread_notifications_count(?:\((?<arguments>[^)]*)\))?/
      Rails.root.glob('app/**/*.{rb,erb}').flat_map do |file|
        code = file.each_line.reject { |line| line.strip.start_with?('#', '<%#') }
        code.flat_map do |line|
          line.to_enum(:scan, pattern).map do
            [file.relative_path_from(Rails.root).to_s, Regexp.last_match[:receiver], Regexp.last_match[:arguments]]
          end
        end
      end
    end

    # The scan has to find calls at all, or the claim below is empty. It found ten
    # or more while the inbox of an organisation, the bell and the briefing counted
    # through this method; they count the notifications of the navigation now
    # (Notifications::UnreadSplit, whose organisation is a required keyword). The
    # last caller on a user, the unused badge partial, went on 2026-12-07; the
    # briefing's method of the same name is what proves the scan still reads calls.
    it 'is asked by no caller: every call names an organisation' do
      expect(calls.map { |file, receiver, _arguments| [file, receiver] })
        .to include(['app/components/overview/unread_summary_component.rb', 'briefing'])

      on_a_user = calls.reject { |_file, receiver, _arguments| receiver == 'briefing' }
      expect(on_a_user.select { |_file, _receiver, arguments| arguments.to_s.strip.empty? }).to eq([])
    end
  end

  # A reactivated member reads again: the rule is derived, nothing was deleted.
  it 'brings the row back with the membership' do
    row = row_for(deactivated)
    expect(reads?('the rule (Notification.accessible_for)', deactivated, row)).to be false

    Membership.where(user_id: deactivated.id, organisation_id: organisation.id).update_all(active: true)
    expect(reads?('the rule (Notification.accessible_for)', deactivated, row)).to be true
  end

  # A token made for some projects reads what belongs to them. A conversation
  # belongs to no project (its project is a label), so such a token reads no row
  # about one, also for somebody who takes part.
  describe 'a token limited to some projects' do
    it 'lists and counts no row about a conversation' do
      row = row_for(participant)
      in_org do
        create(:project_permission, user: participant, project: project, tickets_access: 'read_write')
      end
      token = create(:personal_access_token, user: participant, organisations: [organisation],
                                             project_scopes: { organisation => [project] })

      page = Prosopite.pause { Notifications::InboxQuery.call(user: participant, reach: token.reach, status: 'all') }

      expect(token.reach.project_ids_for(organisation.id)).to eq([project.id])
      expect(page.rows.map(&:id)).not_to include(row.id)
      expect(page.unread_total).to eq(0)
    end
  end

  # The other rows of an inbox are untouched by the new term: a system message
  # (no project) and a row about a ticket stand as before, for the person who
  # takes part and for the one who does not.
  describe 'the other kinds of rows' do
    def other_rows(user)
      in_org do
        create(:project_permission, user: user, project: project, tickets_access: 'read_only') unless
          ProjectPermission.exists?(user: user, project: project)
        ticket = create(:ticket, project: project, organisation: organisation, creator: author)
        [create(:notification, recipient: user, organisation: organisation, project: nil, notifiable: organisation,
                               channel: 'in_app', state: 'queued'),
         create(:notification, recipient: user, organisation: organisation, project: project, notifiable: ticket,
                               channel: 'in_app', state: 'queued')]
      end
    end

    it 'keeps a system message and a ticket row for a participant and for somebody who left' do
      [participant, removed].each do |user|
        row_for(user)
        kept = other_rows(user)
        Current.reset

        ids = Prosopite.pause do
          in_org { Notification.where(recipient: user).accessible_for(user, organisation).pluck(:id) }
        end
        expect(ids).to include(*kept.map(&:id))
      end
    end
  end
end
