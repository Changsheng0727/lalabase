# frozen_string_literal: true

# Asks a member to hand over their conversations before they leave ("Um Übergabe
# bitten" in the "···" of a member on the members page): one row in the member's
# inbox, written as the two direct notifiers write theirs (no activity, no fanout).
#
# What the row is has one owner, Conversations::HandoverRequest: a system message
# whose subject is the organisation, the admin its actor, no project, and the
# action in its payload. It names no conversation and holds no id of one, so the
# answer is the same whether the member has conversations or not.
#
# The policy is asked again under a lock of the member's row (FOR SHARE, the one
# row it locks): a deactivation that committed after the caller found the
# membership is seen there, and one that comes later waits for this transaction.
# So nobody who reads nothing any more gets a request; a membership removed in
# between is refused the same way. Only the member's state is held: the asking
# admin's rights are read as they stand, a demotion that commits meanwhile is not
# waited for.
#
# At most one row a day per admin and member: the fingerprint holds the action,
# the organisation, both people and the date of the application. A second request
# that day writes nothing and succeeds; the unique index refuses a request that
# raced it, and that counts as done as well. No mail goes and no preference is
# asked. The row is announced after the commit (Notifications::AnnounceRows).
module Actors
  class RequestConversationHandover < BaseActor
    include Notifications::Constants

    def initialize(membership:, current_user:)
      super()
      @membership = membership
      @current_user = current_user
    end

    def record
      @row
    end

    def perform
      ActsAsTenant.with_tenant(organisation) do
        member = Membership.lock('FOR SHARE').find_by(id: @membership.id)
        refuse! unless member && MembershipPolicy.new(current_user, member).request_handover?

        @row = write_row unless written_today?
      end
    end

    def enqueue_jobs
      row = @row
      enqueue_after_commit { Notifications::AnnounceRows.call(rows: [row], organisation: organisation) } if row
    end

    private

    def organisation
      @membership.organisation
    end

    def written_today?
      Notification.exists?(recipient_id: @membership.user_id, channel: CHANNEL_IN_APP, dedupe_fingerprint: fingerprint)
    end

    # A savepoint of its own: a request that raced this one between the question
    # above and the insert ends here, and the actor's transaction goes on. It meets
    # the other row at the check of the model (the other committed in between) or at
    # the unique index (both wrote at once); either way the request is done already.
    # Any other refusal of the row goes to the mapping of BaseActor.
    def write_row
      Notification.transaction(requires_new: true) do
        row = Notification.new(row_attributes)
        next row if row.save
        raise ActiveRecord::RecordInvalid, row unless row.errors.of_kind?(:dedupe_fingerprint, :taken)
      end
    rescue ActiveRecord::RecordNotUnique
      nil
    end

    def row_attributes
      now = Time.current
      { organisation: organisation, recipient_id: @membership.user_id, actor_id: current_user.id,
        notifiable: organisation, project: nil, event_type: EVENT_TYPE_SYSTEM_MESSAGE, channel: CHANNEL_IN_APP,
        priority: PRIORITY_NORMAL, score: Notifications::ScoreCalculator::DEFAULT_EVENT_SCORE,
        group_key: "#{Conversations::HandoverRequest::ACTION}:#{organisation.id}", group_count: 1,
        first_event_at: now, happened_at: now, last_event_at: Notifications::RowEvents.arrival(at: now),
        payload: { 'action' => Conversations::HandoverRequest::ACTION }, dedupe_fingerprint: fingerprint }
    end

    def fingerprint
      @fingerprint ||= Digest::SHA256.hexdigest(
        [Conversations::HandoverRequest::ACTION, organisation.id, current_user.id, @membership.user_id,
         Date.current.iso8601].join(':')
      )
    end

    def refuse!
      raise ActorError.new(I18n.t('services.actors.request_conversation_handover.forbidden'), code: :forbidden)
    end
  end
end
