# frozen_string_literal: true

# "(Gast)" at a person a conversation names (a row of a list, its last line, the people of
# the lane): a participant whose role in the conversation's organisation takes no seat
# (Role#billable false), the guest role an invitation into a conversation gives among them.
# Their organisation is the conversation's, never the page's: above the organisations one
# person can be a guest in one row and a member in the next.
#
# Read once per page, for every organisation the viewer is an active member of, so a list
# above the organisations asks no question per row. What it reads is the role of people
# the page already names, and it changes nothing about who reads what.
module ConversationGuestsHelper
  def conversation_person_name(person, organisation_id)
    name = viewer_display_name(person)
    return name unless person && conversation_guest_ids(organisation_id).include?(person.id)

    t('views.organisations.conversations.shared.guest_name', name: name)
  end

  # The organisation of what a list names of a conversation: a Conversation, or above the
  # organisations a Conversations::AcrossOrganisations::Row (which carries the record).
  def conversation_organisation_id(conversation)
    conversation.try(:organisation_id) || conversation.organisation&.id
  end

  private

  # Memoised per request and viewer in Current (reset between requests), not in the view.
  def conversation_guest_ids(organisation_id)
    memo = (Current.conversation_guest_ids_memo ||= {})
    by_organisation = (memo[current_user.id] ||= conversation_guest_ids_by_organisation)
    by_organisation[organisation_id] || Set.new
  end

  # Membership carries no tenant; Role does, so its rows are named by organisation, never
  # through the tenant of the request (above the organisations there is none).
  def conversation_guest_ids_by_organisation
    organisation_ids = Membership.active.where(user_id: current_user.id).select(:organisation_id)
    roles = ActsAsTenant.without_tenant { Role.where(organisation_id: organisation_ids, billable: false).select(:id) }
    Membership.where(organisation_id: organisation_ids, role_id: roles).pluck(:organisation_id, :user_id)
              .group_by(&:first).transform_values { |pairs| pairs.to_set(&:last) }
  end
end
