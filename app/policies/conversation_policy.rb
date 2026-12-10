# frozen_string_literal: true

# Who may do what with a conversation. The policy has no rule of its own: it
# asks Conversation.visible_to, the one place that says who reads a
# conversation (a participant row AND an active membership in its
# organisation).
#
# ⚠️ No shortcut. Other policies open with "an admin of the account sees
# everything", and several look at the rights somebody holds elsewhere. Neither
# may stand here: a conversation is correspondence between the people in it.
# An admin who does not take part reads nothing, not a title and not a
# number, and the label a conversation carries gives no right at all.
# spec/architecture/conversation_visibility_guard_spec.rb reads this file for
# both terms.
#
# Every question about a conversation first asks whether the person reads it.
# What a question needs beyond that is said at the question.
class ConversationPolicy < ApplicationPolicy
  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.visible_to(user)
    end
  end

  def show?
    participant?
  end

  def create_post?
    participant?
  end

  # The title and the label.
  def update?
    participant?
  end

  def archive?
    participant?
  end

  def mute?
    participant?
  end

  def read?
    participant?
  end

  def add_participant?
    participant?
  end

  def remove_participant?
    participant?
  end

  # Accepting or declining a successor proposed for the conversation: whoever
  # reads it and is alone in it (Conversation#alone_for?). Nobody else, also not
  # whoever proposed: the decision belongs to the person left.
  def decide_successor?
    participant? && record.alone_for?(user)
  end

  # Starting a conversation: any active member of the organisation.
  def create?
    organisation.present? && active_member?(organisation.id, user.id)
  end

  # Bringing somebody in by address (an invitation as a guest), and sending
  # that invitation again: whoever may start the conversation (a new one) or
  # reads it (one that exists), and only while their own role in the
  # organisation takes a seat. A guest never invites: an invitation makes a
  # membership, and that is for the people the organisation pays for. A new
  # conversation is started in the organisation of the request (create?), so
  # one that names another organisation is refused.
  def invite_guest?
    return participant? && seat_holder?(record.organisation_id) unless record.new_record?

    create? && record.organisation_id == organisation.id && seat_holder?(organisation.id)
  end

  # The creator deletes. Once the creator is no active member of the
  # organisation any more, every participant who still reads may.
  def destroy?
    return false unless participant?

    record.creator_id == user.id || !creator_active_member?
  end

  private

  def participant?
    record.visible_to?(user)
  end

  def creator_active_member?
    active_member?(record.organisation_id, record.creator_id)
  end

  # Membership carries no tenant, so the organisation is named. Asked of the
  # table every time, not of the user object: the yes an object remembers
  # would outlive a deactivation.
  def active_member?(organisation_id, user_id)
    Membership.active.exists?(organisation_id: organisation_id, user_id: user_id)
  end

  # An active membership whose role is billable, read from the tables now. A
  # membership without a role takes no seat either. Role is tenanted: the roles
  # are named by the organisation asked about, never through the tenant of the
  # request, which may be another organisation's.
  def seat_holder?(organisation_id)
    billable_roles = ActsAsTenant.without_tenant do
      Role.where(organisation_id: organisation_id, billable: true).select(:id)
    end
    Membership.active.where(organisation_id: organisation_id, user_id: user.id, role_id: billable_roles).exists?
  end
end
