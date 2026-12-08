# frozen_string_literal: true

class InvitationPolicy < ApplicationPolicy
  class Scope < ApplicationPolicy::Scope
    def resolve
      return ActsAsTenant.without_tenant { Invitation.none } unless @organisation

      if user.account_admin_in?(@organisation)
        scope.where(organisation: @organisation)
      else
        scope.none
      end
    end
  end

  def index?
    true
  end

  def show?
    user_is_admin_in_organisation?
  end

  def new?
    create?
  end

  def create?
    user_is_admin_in_organisation?
  end

  def destroy?
    user_is_admin_in_organisation?
  end

  def copy_link?
    update? && !record.conversation_only?
  end

  # Role and language of an invitation can be changed while it is pending. Once
  # it is accepted they are history: the membership carries the role.
  def update?
    user_is_admin_in_organisation? && !record.accepted?
  end

  # No edit page: the two selects in the list of pending invitations are the form.
  def edit?
    false
  end

  # Not an invitation sent for conversations: its period runs per conversation
  # (ConversationInvitation#sent_at), and "Erneut einladen" on the line of a
  # conversation sends it again there, by somebody who takes part. A new period
  # from here would bring the address into no conversation (the acceptance joins
  # those whose period runs) or, without the rows, into all of them. It can be
  # withdrawn here.
  def resend?
    update? && !record.conversation_only?
  end

  private

  def user_is_admin_in_organisation?
    # For new records use the organisation from the context
    org = record.organisation || @organisation
    return false unless org

    !!user.account_admin_in?(org)
  end
end
