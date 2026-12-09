# frozen_string_literal: true

# The participant rows Conversations::AloneSweepJob looks at once an hour:
# somebody who is alone in a conversation (nobody else reads it, and no
# invitation into it waits for somebody else), and somebody who was and is
# not any more. The job asks every row again under the lock of its
# conversation (Conversation#state_for) before it writes; these reads only
# narrow, so that a run does not spend its batch on rows it would leave as they
# are and the rows behind them wait.
#
# A read of the system, across the organisations, and nobody's. It lives
# beside the models because the conversation guard keeps every other read of
# the conversation models outside app/models to Conversation.visible_to, which
# answers for one person (spec/architecture/conversation_visibility_guard_spec.rb).
# Without the tenant, because it reads every organisation the job names.
#
# COMPANY is the question of Conversation#somebody_else_for? in SQL, for the
# person of the row: another participant who reads (an active membership in
# the organisation, an account that is one), or an invitation into the
# conversation whose period there runs and which can still be accepted, to
# another address than the one the person signs in with (both addresses as
# Invitation.normalized_email_node spells them). Should the two drift apart,
# the job still decides by #state_for; a row this takes wrongly for alone is
# looked at again at every run, and one it takes wrongly for company is never
# handed on, so its person gets no mail. Each period is asked at its own row
# (conversation_invitations.sent_at): an invitation sent for another
# conversation moves its own sent_at along, not the period here.
#
# Entry points: organisations, ended, begun, alone, mark!, clear!
class ConversationAloneSpells
  COMPANY = <<~SQL.squish
    (EXISTS (SELECT 1 FROM conversation_participants others
               JOIN memberships ON memberships.user_id = others.user_id
                               AND memberships.organisation_id = others.organisation_id
                               AND memberships.active
               JOIN users ON users.id = others.user_id AND users.deleted_at IS NULL
              WHERE others.conversation_id = conversation_participants.conversation_id
                AND others.user_id <> conversation_participants.user_id)
     OR EXISTS (SELECT 1 FROM conversation_invitations
                  JOIN invitations ON invitations.id = conversation_invitations.invitation_id
                 WHERE conversation_invitations.conversation_id = conversation_participants.conversation_id
                   AND conversation_invitations.sent_at >= :since
                   AND invitations.accepted_at IS NULL
                   AND invitations.sent_at >= :since
                   AND %<invited>s <>
                       (SELECT %<own>s FROM users WHERE users.id = conversation_participants.user_id)))
  SQL

  # The person of the row reads the conversation: an active membership in its
  # organisation and an account that is one (the terms of Conversation.visible_to
  # beside the row itself).
  READS = <<~SQL.squish
    EXISTS (SELECT 1 FROM memberships
             WHERE memberships.user_id = conversation_participants.user_id
               AND memberships.organisation_id = conversation_participants.organisation_id
               AND memberships.active)
    AND EXISTS (SELECT 1 FROM users
                 WHERE users.id = conversation_participants.user_id AND users.deleted_at IS NULL)
  SQL

  # The organisations that hold a conversation, for the job to ask whether
  # conversations are on there (Conversations.enabled_in?): it looks at no
  # other.
  def self.organisations
    ActsAsTenant.without_tenant do
      Organisation.where(id: ConversationParticipant.select(:organisation_id)).to_a
    end
  end

  # Marked rows (alone_notified_at) beside whom somebody reads again, or whom
  # an invitation waits for: the spell ended. With their conversation and user.
  def self.ended(organisation_ids:, limit:, now: Time.current)
    ActsAsTenant.without_tenant do
      rows(organisation_ids).where.not(alone_notified_at: nil)
                            .where(company(now))
                            .order(:id).limit(limit).to_a
    end
  end

  # Unmarked rows of people who read their conversation and are alone in it:
  # a spell began. Ordered by organisation and person, so the rows of one
  # person stand together (one mail each), at most `limit`.
  def self.begun(organisation_ids:, limit:, now: Time.current)
    ActsAsTenant.without_tenant do
      alone_rows(organisation_ids, now).where(alone_notified_at: nil)
                                       .order(:organisation_id, :user_id, :conversation_id).limit(limit).to_a
    end
  end

  # The rows of people who read their conversation and are alone in it, in one
  # organisation, marked or not: the conversations a successor is proposed for
  # (Conversations::SuccessorProposalJob, which asks every row again under the
  # lock of its conversation, ConversationSuccessions.propose!). Ordered by
  # person, so the rows of one person stand together (one mail each). Under
  # the tenant of that organisation, which the caller sets.
  def self.alone(organisation_id:, now: Time.current)
    alone_rows([organisation_id], now).order(:user_id, :conversation_id).to_a
  end

  # Under the caller's transaction and the tenant of the row's conversation:
  # locks the conversation, then the row (the order of every write of a
  # conversation), and marks the row when it has no mark yet and its person
  # reads the conversation and is alone in it (Conversation#state_for). Returns
  # the conversation it marked, else nil.
  def self.mark!(row, at: Time.current)
    conversation, participant = locked(row)
    user = row.user
    return nil unless conversation && participant && user && participant.alone_notified_at.nil?
    return nil unless conversation.visible_to?(user) && conversation.alone_for?(user)

    participant.update_columns(alone_notified_at: at, updated_at: at)
    conversation
  end

  # The same locks; takes the mark away when the person of the row is not alone
  # any more. Whether the row was cleared.
  def self.clear!(row, at: Time.current)
    conversation, participant = locked(row)
    return false unless conversation && participant&.alone_notified_at
    return false if row.user && conversation.alone_for?(row.user)

    participant.update_columns(alone_notified_at: nil, updated_at: at)
    true
  end

  def self.locked(row)
    conversation = Conversation.preload(:organisation).lock('FOR NO KEY UPDATE').find_by(id: row.conversation_id)
    [conversation, conversation && ConversationParticipant.lock('FOR NO KEY UPDATE').find_by(id: row.id)]
  end
  private_class_method :locked

  def self.rows(organisation_ids)
    ConversationParticipant.joins(:conversation).where(organisation_id: organisation_ids)
                           .preload(:user, conversation: :organisation)
  end
  private_class_method :rows

  # Rows of people who read a conversation that is not closed and in which
  # nobody keeps them company (COMPANY, READS).
  def self.alone_rows(organisation_ids, now)
    rows(organisation_ids).where(conversations: { frozen_at: nil }).where(READS).where.not(company(now))
  end
  private_class_method :alone_rows

  def self.company(now)
    sql = format(COMPANY, invited: Invitation.normalized_email_node.to_sql, own: login_address_node.to_sql)
    ConversationParticipant.sanitize_sql_array([sql, { since: now - Invitation::VALIDITY }])
  end
  private_class_method :company

  # The address the person signs in with, spelled as an invitation's address
  # is compared (Invitation.normalized_email_node).
  def self.login_address_node
    trimmed = Arel::Nodes::NamedFunction.new('BTRIM', [User.arel_table[:email], Arel::Nodes.build_quoted(Invitation::ADDRESS_BLANKS)])
    Arel::Nodes::NamedFunction.new('LOWER', [trimmed])
  end
  private_class_method :login_address_node
end
