# frozen_string_literal: true

# The people somebody may write to in a new conversation of an organisation:
#   * the active members this person may see (MembershipPolicy::Scope: for an
#     account admin every member, for everybody else the people of the
#     projects they reach and the staff of the whole organisation),
#   * and every active account admin, also for a person who reaches no project
#     (a customer without one still finds somebody to write to),
#   * never the person themselves.
# Never the whole list of members: an external member of one project must not
# learn from this form who else is a member.
#
# The form offers these people, and Actors::StartConversation looks every
# recipient up among them again: an id sent by hand that is not in here refuses
# the conversation, as an id of nobody does.
#
# A search (search:, API 1.20 conversations.recipients) narrows these people
# to the ones whose name holds the text, in any case; it never widens them.
# Without it the list is the one the web form shows.
#
# Runs under the tenant of the organisation.
#
# Entry point: for
module Conversations
  class Recipients
    # @return [ActiveRecord::Relation<User>]
    # @param search [String, nil] a part of the name; blank is no search
    def self.for(user:, organisation:, search: nil)
      new(user: user, organisation: organisation, search: search).users
    end

    def initialize(user:, organisation:, search: nil)
      @user = user
      @organisation = organisation
      @search = search
    end

    def users
      people = User.where(id: visible_members.select(:user_id))
                   .or(User.where(id: account_admins.select(:user_id)))
                   .where.not(id: @user.id)
      @search.blank? ? people : named(people)
    end

    private

    # First and last name as one text, the way a name reads; % and _ of the
    # search are taken as they are.
    def named(people)
      people.where("CONCAT_WS(' ', users.first_name, users.last_name) ILIKE ?",
                   "%#{User.sanitize_sql_like(@search)}%")
    end

    def active_memberships
      Membership.active.where(organisation_id: @organisation.id)
    end

    # The policy scope reads the organisation from the tenant; the term above
    # names it a second time.
    def visible_members
      ActsAsTenant.with_tenant(@organisation) { Pundit.policy_scope!(@user, active_memberships) }
    end

    def account_admins
      active_memberships.where(role_id: Role.where(organisation_id: @organisation.id, title: Role::ACCOUNT_ADMIN_TITLE)
                                            .select(:id))
    end
  end
end
