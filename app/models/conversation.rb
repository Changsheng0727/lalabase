# frozen_string_literal: true

# A conversation: messages between members of one organisation, for instance
# between an agency and its client. It holds the frame (who started it, an
# optional title, an optional project as a label); the messages are
# ConversationPost rows, the people ConversationParticipant rows.
#
# WHO READS A CONVERSATION is decided in one place, the scope .visible_to:
# somebody who has a participant row AND is an active member of the
# conversation's organisation. Nothing else opens it.
#
# * No right on a project. The project is a label somebody put on the
#   conversation. A member with every right on that project who does not take
#   part reads nothing.
# * No admin role. An account admin who does not take part reads nothing, not
#   a title and not a number. A conversation is correspondence between the
#   people in it.
# * No participant row, no reading. A participation ends by deleting its row.
# * No active membership, no reading. A deactivated member keeps the row and
#   reads nothing until the membership is active again. The end of a
#   membership ends the person's participations in the organisation
#   (ConversationParticipationRelease).
# * No account, no reading. An erased account is not among the users any more.
#
# #visible_to? asks the scope and has no rule of its own. #visible_participants
# is the same rule from the other end (who of the participants reads now).
# ConversationPost.visible_to and ConversationPolicy are built on the scope.
# Guard: spec/architecture/conversation_visibility_guard_spec.rb refuses a read
# past the rule and the two terms above inside it.
#
# The rows are written by the actors of the conversations in app/services/actors
# (start, post, read, add and remove a participant, mute, archive) and read by
# the pages of
# Organisations::ConversationsController, behind the switch of the conversations
# (Conversations: the instance switch, else the organisation's own).
#
# ⚠️ For whoever writes the first one: the model checks that a PARTICIPANT is an
# active member of the organisation. It does not check the creator. The writer
# takes the creator from the signed-in member; a creator who never was a
# member would count as "gone" at once, and ConversationPolicy#destroy? would
# then let every participant delete.
class Conversation < ApplicationRecord
  MAX_TITLE_LENGTH = 255
  # The two answers of #state_for; the token API hands them out as they are.
  STATE_OPEN = 'open'
  STATE_ALONE = 'alone'

  # A time of the people who left, from before the order became positions;
  # never written. read_by_departed_position holds that mark now.
  self.ignored_columns += %w[read_by_departed_until]

  # The references to rows of an organisation, declared BEFORE acts_as_tenant:
  # acts_as_tenant 1.0.1 checks the tenant only of references declared before
  # the call, and only through the current tenant. same_organisation_references
  # holds them to the row's organisation on top, with or without a tenant set.
  TENANT_REFERENCES = %i[project].freeze

  belongs_to :project, optional: true

  acts_as_tenant(:organisation)

  belongs_to :creator, class_name: 'User'

  # Through the model, never by a raw delete: the database cascade removes the
  # rows of the posts and leaves their rich text behind.
  has_many :conversation_participants, dependent: :destroy
  # The posts go with their rich text in statements of their own, still inside
  # destroy and in this place among the dependents (#delete_posts). Through the
  # destroy of each post, a conversation of 2,000 posts took about 8,000
  # statements and over three seconds.
  has_many :conversation_posts, dependent: nil
  before_destroy :delete_posts
  # The invitations sent for this conversation (P8). The database removes them
  # with the conversation; they hold no rich text.
  has_many :conversation_invitations, dependent: :delete_all
  # A participant's mute (mode mute, Actors::MuteConversation): the one kind of
  # subscription a conversation has. Gone with the conversation.
  has_many :notification_subscriptions, as: :subscribable, dependent: :delete_all
  # The successors proposed for it (ConversationSuccessorProposal). The database
  # removes them with the conversation; they hold no rich text.
  has_many :conversation_successor_proposals, dependent: :delete_all

  # Its destroy is THE way to delete a conversation (Actors::DestroyConversation
  # calls it under the lock of the row; spec/architecture/conversation_delete_path_guard_spec.rb).
  # Besides the rows above it takes the open invitations sent for it alone and
  # the inbox rows about it. The invitations are noted before the links go
  # (prepend: the dependents above run as callbacks too).
  before_destroy :note_sent_invitations, prepend: true
  after_destroy :delete_inbox_rows
  after_destroy :delete_left_invitations

  before_validation :normalize_title
  before_validation :start_the_clock, on: :create

  validates :title, length: { maximum: MAX_TITLE_LENGTH }
  # The database takes no NUL in a text: refused here, it is the form's answer, not a 500.
  validates :title, format: { without: /\0/, message: :invalid }
  validates :last_post_at, presence: true
  validate :same_organisation_references

  # THE read rule. Inside the tenant like every query of this model, so it
  # raises without one. Each conversation once, and it chains.
  # Three terms: a participant row, an active membership in the organisation of
  # the conversation, and an account that still is one (User leaves erased
  # accounts out by itself, which is also what #visible_participants reads).
  scope :visible_to, lambda { |user|
    next none if user.nil?

    where(id: ConversationParticipant.where(user_id: user.id).select(:conversation_id))
      .where(organisation_id: Membership.active.where(user_id: user.id).select(:organisation_id))
      .where(User.where(id: user.id).arel.exists)
  }

  def visible_to?(user)
    self.class.visible_to(user).exists?(id: id)
  end

  # The archive is a person's own, on their participant row
  # (Actors::ArchiveConversation). Both scopes narrow; they open nothing, so
  # they stand behind the read rule (policy_scope(Conversation).archived_by(user)).
  scope :archived_by, lambda { |user|
    where(id: ConversationParticipant.where(user_id: user.id).where.not(archived_at: nil).select(:conversation_id))
  }
  scope :not_archived_by, lambda { |user|
    where.not(id: ConversationParticipant.where(user_id: user.id).where.not(archived_at: nil).select(:conversation_id))
  }

  # How many OTHER people who read keep a conversation off a person's handover list:
  # with fewer, at most one person would stay without them (.short_without).
  HANDOVER_COMPANY = 2

  # The handover list of a person (?handover=1, ConversationsHelper::HANDOVER_PARAM):
  # the conversations in which, without this person, at most one other person would
  # stay: fewer than two OTHER participants who read now (a participant row, an
  # active membership in the organisation, an account that is one:
  # ConversationAloneSpells::READS). An invitation that runs is nobody yet, and the
  # person's archive and the mark frozen_at are not asked. It narrows and opens
  # nothing, so it stands behind the read rule
  # (policy_scope(Conversation).short_without(user)).
  scope :short_without, lambda { |user|
    company = ConversationParticipant.where.not(user_id: user.id).where(ConversationAloneSpells::READS)
                                     .group(:conversation_id).having('COUNT(*) >= ?', HANDOVER_COMPANY).select(:conversation_id)
    where.not(id: company)
  }

  # Whether the person put this conversation into their archive.
  def archived_by?(user)
    return false if user.nil?

    conversation_participants.where(user_id: user.id).where.not(archived_at: nil).exists?
  end

  # THE question whether a person muted this conversation: a mute keeps the
  # inbox row away (Notifications::ConversationNotifier) and, for a sender of
  # mail, the mail. Asked of the stored subscription and nothing else.
  def muted_by?(user)
    return false if user.nil?

    notification_subscriptions.mode_mute.exists?(user_id: user.id)
  end

  # The same question for every participant at once: the ids of the people who
  # muted this conversation.
  def muted_user_ids
    notification_subscriptions.mode_mute.pluck(:user_id)
  end

  # The next position in the conversation `id`: 1, 2, 3, the ONE order of its
  # posts (ConversationPost.in_order). Every reader lists by it, pages by it,
  # and a participant's read mark is one of these numbers.
  #
  # Why a counter on this row and not a time or a sequence of the database:
  # the UPDATE takes the lock of the conversation row and holds it until the
  # transaction ends. So a position is given only after every earlier one has
  # committed or rolled back: positions follow the order the posts COMMIT in,
  # without a gap, also for a writer that forgot the lock every write of a
  # conversation takes first. A reader who was shown position n has therefore
  # seen everything up to n that will ever exist, and a post that arrives later
  # is always behind every mark that was booked before it. A time cannot
  # promise that (two posts of one instant, two servers with two clocks), and a
  # database sequence hands its numbers out at the INSERT, not at the commit.
  #
  # Inside the tenant like every query of this model, and inside a transaction:
  # the second statement reads what the first wrote while the lock is held.
  def self.take_post_position!(id)
    transaction do
      where(id: id).update_all('last_post_position = last_post_position + 1')
      where(id: id).pick(:last_post_position) || raise(ActiveRecord::RecordNotFound)
    end
  end

  # Called while the writer holds the conversation lock. A clock adjustment must
  # never move a conversation backwards in the list.
  def advance_last_post_at!(post)
    update!(last_post_at: [last_post_at, post.created_at].max)
  end

  # The clock of the one open mail about this conversation, for the
  # participants `user_ids` a post just told (Conversations::MailJob reads it):
  # started at `at` where no clock runs, and left alone where one runs, so a
  # later post never moves it. A clock whose job is gone (an enqueue that failed
  # after the commit, a job that gave up) is found by Conversations::MailSweepJob,
  # which gives it a job again (ConversationMailClocks.lost). Called under the
  # lock of the conversation row, before the rows of the inbox
  # (Notifications::ConversationNotifier: the conversation, then participant
  # rows, then notification rows). Returns the ids of the users whose clock
  # started now; each gets one job.
  def start_mail_clocks!(user_ids, at:)
    return [] if user_ids.empty?

    rows = conversation_participants.where(user_id: user_ids, mail_open_since: nil)
    started = rows.order(:id).lock('FOR NO KEY UPDATE').pluck(:user_id)
    return [] if started.empty?

    conversation_participants.where(user_id: started).update_all(mail_open_since: at, updated_at: Time.current)
    started
  end

  # Whether `user` has yet to read one of the posts `post_ids` names: one of them
  # stands behind their read mark (last_read_position, the newest post they were
  # shown). False for somebody who takes no part. The mail about new messages
  # leaves only while this holds (Notifications::DeliveryRules): written when its
  # posts were unread, it can reach EmailDeliveryJob much later (handed over
  # again by Conversations::MailSweepJob, a retry, the admin's resend), and a
  # mail about messages the person read meanwhile tells nothing new.
  def unread_among?(user, post_ids)
    mark = conversation_participants.where(user_id: user.id).pick(:last_read_position)
    return false if mark.nil?

    conversation_posts.where(id: post_ids).after_position(mark).exists?
  end

  # The people of a conversation with it, for a list or a head that names who
  # takes part: one query for all conversations of a page.
  #
  # ⚠️ Only behind the rule (policy_scope(Conversation).with_people): it loads
  # the participant rows as they are and asks nothing itself. It is a scope of
  # the model because a reader outside the models may not preload this
  # association: a preloaded list holds every row, and whoever reads it as
  # "the people who read" would be wrong (#visible_participants answers that).
  scope :with_people, -> { includes(conversation_participants: :user) }

  # Everybody with a participant row, as users, in the order they came: also a
  # member who is deactivated at the moment (still in the conversation, and
  # reading again when the membership is back). An erased account is no user
  # any more and is left out. Not the people who READ now: that is
  # #visible_participants.
  def people
    conversation_participants.sort_by { |row| [row.created_at, row.id] }.filter_map(&:user)
  end

  # How far `user` has read: the position of the newest post a page of theirs
  # said it showed (Actors::MarkConversationRead), 0 for nothing or nobody.
  def read_position_of(user)
    conversation_participants.where(user_id: user.id).pick(:last_read_position).to_i
  end

  # The participants who read this conversation now, as users: whoever is in
  # here gets the conversation from .visible_to, and nobody else does.
  def visible_participants
    User.where(id: conversation_participants.select(:user_id))
        .where(id: Membership.active.where(organisation_id: organisation_id).select(:user_id))
  end

  # Whom this conversation waits for: the rows that sent an invitation for it
  # (ConversationInvitation, each with its period here), whose invitation
  # nobody accepted, or was accepted only after the period here had ended
  # (through another conversation it was sent for: the person joined that one,
  # not this one, and this one waits as before and learns nothing of the other).
  # Expired ones too: the line says so and offers to send them again. Only for a
  # conversation that came through the rule, like its posts.
  def waiting_invitations
    conversation_invitations.joins(:invitation)
                            .where('invitations.accepted_at IS NULL OR ' \
                                   'conversation_invitations.sent_at < invitations.accepted_at - make_interval(secs => ?)',
                                   Invitation::VALIDITY.to_i)
  end

  # The same rows as the status line of the lane lists them: in the order they
  # were sent for this conversation, then by address (stored stripped and in
  # lower case: Conversations::GuestInvitation.addresses), with the invitation
  # and the person who invited.
  def waiting_invitations_in_order
    waiting_invitations.preload(:invitation, :added_by)
                       .order(:sent_at, Invitation.arel_table[:email], :id)
  end

  # Somebody invited into it can still accept, and its period here runs: the
  # conversation waits for them, so whoever takes part is not alone in it
  # (Actors::PostToConversation). `except` leaves invitations to these addresses
  # out (as Invitation#normalized_email spells them).
  def awaiting_invitation?(except: [])
    conversation_invitations.running_at(Time.current).joins(:invitation).merge(Invitation.redeemable)
                            .merge(Invitation.addressed_to_none_of(except)).exists?
  end

  # Whether `user` writes to somebody in it: another person reads it, or somebody
  # invited into it can still accept (#awaiting_invitation?), by an address other
  # than the one the user signs in with (nobody can tell whose address an invitation
  # names, and one to that address is accepted by the user's account alone; one to
  # their contact address makes the account of whoever accepts it). The one answer
  # for Actors::PostToConversation, which refuses a message as `alone` without, and
  # for the state (#state_for).
  def somebody_else_for?(user)
    visible_participants.where.not(id: user.id).exists? || awaiting_invitation?(except: [user.login_email_address])
  end

  # What a message `user` writes here meets: STATE_OPEN (somebody else reads it, or
  # an invitation into it can still be accepted by somebody else:
  # #somebody_else_for?), else STATE_ALONE. Waiting for an invitation is no state of
  # its own: it is open, and the line of the waiting invitations says so. The mark
  # frozen_at is no state either: whoever is asked about reads the conversation, so
  # somebody reads it, whatever the mark says.
  #
  # The ONE owner of the state, for a person: an invitation to the address
  # somebody signs in with is nobody else for them. The token API names it
  # (Api::V1::ConversationsController), the page draws the notice above the reply
  # field and locks the field by it (organisations/conversations/_alone), and
  # Conversations::AloneSweepJob asks it again under the lock before it marks a
  # spell. Actors::PostToConversation refuses by the same question.
  def state_for(user)
    somebody_else_for?(user) ? STATE_OPEN : STATE_ALONE
  end

  def alone_for?(user)
    state_for(user) == STATE_ALONE
  end

  # Whose leaving left `user` alone, for the notice above the reply field (_alone)
  # and its mail: the newest entry after which the people of this conversation
  # were not the ones they were (Conversations::Timeline::AUDIENCE_EVENTS), when
  # that entry is somebody leaving (LEAVING_EVENTS) and nothing that writes no
  # entry can have kept `user` company after it: no other participant row
  # stands (a deactivated member keeps theirs, and when the deactivation came is
  # not known), and no invitation into it ran after that moment that somebody
  # else could still accept then (the end of its period here writes no entry).
  # Else nil, and the notice names nobody: in doubt, nobody is named. A
  # deactivated member is never named: the head still lists them. At most three
  # queries. Returns the entry; its subject_user may be an erased account (nil),
  # which the notice and the mail name as nobody. The entry still says whose
  # leaving it was: an own removal keeps the mail back after an erasure too.
  #
  # Not seen: an invitation withdrawn after the entry (its rows go with it), and
  # the participation of an erased account that Conversations::AloneSweepJob
  # ends without an entry. The entry then names somebody who did leave, earlier.
  def departure_that_left_alone(user)
    entry = conversation_posts.where(kind: 'system', system_event: Conversations::Timeline::AUDIENCE_EVENTS)
                              .in_order.last
    return nil unless entry && Conversations::Timeline::LEAVING_EVENTS.include?(entry.system_event)
    return nil if conversation_participants.where.not(user_id: user.id).exists?
    return nil if invitation_after?(entry.created_at, user)

    entry
  end

  # The proposal `user` may decide here: the open successor proposal, while
  # `user` is alone in the conversation (#alone_for?, or the answer the caller
  # asked already) and the proposal stands (ConversationSuccessorProposal#standing?:
  # the candidate may still join, the proposer is still an active member). Else
  # nil. With its candidate and proposer. For the notice above the reply field
  # (_alone) and for Actors::DecideConversationSuccessor, which asks it again
  # under the lock.
  def successor_proposal_for(user, alone: nil)
    alone = alone_for?(user) if alone.nil?
    return nil unless alone

    proposal = conversation_successor_proposals.undecided.preload(:candidate, :proposed_by).first
    proposal if proposal&.standing?
  end

  # How many of `user`'s messages nobody else has read: their messages behind
  # the furthest read mark of anybody else, the people who left
  # (read_by_departed_position) and every other participant row, a deactivated
  # member's included. A number and never a name: the one read receipt of a
  # conversation, in the mail to somebody left alone in it
  # (ConversationMailer#left_alone). System entries and the messages of others
  # are not counted. Two queries.
  def unread_by_others_count(user)
    others = conversation_participants.where.not(user_id: user.id).maximum(:last_read_position).to_i
    conversation_posts.where(user_id: user.id, kind: 'message')
                      .after_position([read_by_departed_position.to_i, others].max).count
  end

  private

  # An invitation into it whose period here ran at `moment` or began after it,
  # not accepted by then, to another address than the one `user` signs in with
  # (#awaiting_invitation?): it may have waited beside `user` after `moment`.
  def invitation_after?(moment, user)
    conversation_invitations.running_at(moment).joins(:invitation)
                            .where('invitations.accepted_at IS NULL OR invitations.accepted_at > ?', moment)
                            .merge(Invitation.addressed_to_none_of([user.login_email_address])).exists?
  end

  def normalize_title
    self.title = title.to_s.strip.presence
  end

  # The list orders by the last post. Until a post is written, that is the start.
  def start_the_clock
    self.last_post_at ||= Time.current
  end

  # The posts and their rich text in a few statements, whatever their number. A
  # rich text that holds a file (the application writes none: a message is plain
  # text) goes through its own destroy, which takes the file as it always did.
  # A post has nothing else to take along: its translations are a column of its
  # own, and nothing refers to it.
  def delete_posts
    posts = ConversationPost.where(conversation_id: id)
    texts = ActionText::RichText.where(record_type: ConversationPost.name, record_id: posts.select(:id))
    files = ActiveStorage::Attachment.where(record_type: ActionText::RichText.name, record_id: texts.select(:id))
    texts.where(id: files.select(:record_id)).find_each(&:destroy!)
    texts.delete_all
    posts.delete_all
  end

  # The invitations this conversation sends, noted while their link rows still
  # stand. After the delete Invitation.delete_left_by_conversations! takes the
  # open ones no other conversation holds.
  def note_sent_invitations
    @sent_invitation_ids = conversation_invitations.pluck(:invitation_id)
  end

  def delete_left_invitations
    Invitation.delete_left_by_conversations!(@sent_invitation_ids || [])
  end

  # The inbox rows about this conversation go with it, in the two statements
  # ProjectDeletionJob deletes the rows of a project with: the rows are held
  # first, then those without a mail log are deleted. A log written between the
  # two would otherwise fail the delete. A row with a log stays (only an e-mail
  # row gets one, and no inbox shows e-mail rows): the log is how a later bounce
  # finds its person, and its notification_id cannot be empty. That row names a
  # conversation nobody reads, so Notification.readable hides it. The logs are
  # read past their tenant scope, as a plain table: a log may name no
  # organisation, and a row with such a log must stay as well. In the model, so
  # nothing outside it deletes notification rows. A bulk delete skips the
  # callbacks of the rows: an unread count is right at its next read.
  def delete_inbox_rows
    rows = Notification.where(organisation_id: organisation_id, notifiable_type: self.class.name, notifiable_id: id)
    rows.lock.pluck(:id)
    logs = EmailLog.arel_table
    mailed = logs.project(Arel.sql('1')).where(logs[:notification_id].eq(Notification.arel_table[:id])).exists
    rows.where(mailed.not).delete_all
  end

  # The same check as in the glossary (TermCorrection), a copy on purpose: each
  # model names its own references. Read without the tenant's scope: a
  # reference to a row of another organisation must fail, not read as "no row"
  # (an optional reference would pass that way and keep the foreign id).
  # A new target gets its id during autosave. Check it before then, unless
  # the foreign key was overwritten and the cached target is now stale.
  def same_organisation_references
    TENANT_REFERENCES.each do |name|
      reflection = self.class.reflect_on_association(name)
      reference = association(name)
      target = reference.target
      owner = if target&.new_record? && !reference.stale_target?
                target.organisation_id
              else
                id = public_send(reflection.foreign_key)
                next if id.blank? || !will_save_change_to_attribute?(reflection.foreign_key)

                ActsAsTenant.without_tenant { reflection.klass.unscoped.where(id: id).pick(:organisation_id) }
              end
      errors.add(name, :invalid) unless owner && owner == organisation_id
    end
  end
end
