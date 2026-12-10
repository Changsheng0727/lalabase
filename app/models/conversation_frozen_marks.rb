# frozen_string_literal: true

# The mark frozen_at of a conversation: since when nobody reads it (no
# participant row whose person reads it, ConversationAloneSpells::READS: the
# terms of Conversation.visible_to beside the row). Conversations::AloneSweepJob
# is its one writer, once an hour. Nothing decides anything by it: whoever is
# asked about a conversation reads it, so for them somebody reads it, whatever
# the mark says. It keeps the time, which nothing else does: a deactivation
# writes nothing.
#
# * A running invitation is nobody: a conversation whose only hope is an
#   invitation is marked, and loses the mark at the run after the acceptance.
# * A mark that stands keeps its time. Nothing moves in any list: the writes
#   leave last_post_at and updated_at as they are.
# * Up to an hour late both ways. A reactivation right after a mark leaves it
#   standing until the next run, and nobody notices.
#
# A read of the system, across the organisations, and nobody's, so without the
# tenant. It lives beside the models for the reason ConversationAloneSpells
# gives. The job asks every conversation again under its row lock
# (Conversation#visible_participants) before it writes; these reads only
# narrow.
#
# Entry points: begun, ended, mark!, clear!
class ConversationFrozenMarks
  # The conversation has a participant row whose person reads it.
  READ = <<~SQL.squish
    EXISTS (SELECT 1 FROM conversation_participants
             WHERE conversation_participants.conversation_id = conversations.id
               AND #{ConversationAloneSpells::READS})
  SQL

  # Conversations without the mark that nobody reads: at most `limit`, the
  # oldest id first, with their organisation.
  def self.begun(limit:)
    ActsAsTenant.without_tenant do
      Conversation.where(frozen_at: nil).where.not(READ).preload(:organisation).order(:id).limit(limit).to_a
    end
  end

  # Conversations with the mark that somebody reads again: at most `limit`.
  def self.ended(limit:)
    ActsAsTenant.without_tenant do
      Conversation.where.not(frozen_at: nil).where(READ).preload(:organisation).order(:id).limit(limit).to_a
    end
  end

  # Under the caller's transaction and the tenant of the conversation: locks
  # the row (the first lock of every write of a conversation) and sets the mark
  # when there is none and nobody reads the conversation. Whether it marked.
  def self.mark!(conversation, at: Time.current)
    locked = locked(conversation)
    return false unless locked && locked.frozen_at.nil?
    return false if locked.visible_participants.exists?

    locked.update_columns(frozen_at: at)
    true
  end

  # The same lock; takes the mark away when somebody reads the conversation.
  # Whether it cleared.
  def self.clear!(conversation)
    locked = locked(conversation)
    return false unless locked&.frozen_at
    return false unless locked.visible_participants.exists?

    locked.update_columns(frozen_at: nil)
    true
  end

  def self.locked(conversation)
    Conversation.lock('FOR NO KEY UPDATE').find_by(id: conversation.id)
  end
  private_class_method :locked
end
