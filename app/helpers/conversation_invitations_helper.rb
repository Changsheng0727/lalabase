# frozen_string_literal: true

# Invitations into a conversation as the form and the lane show them: whether
# "An" offers to invite an address in this organisation, the addresses a form
# carries, and the status line of a conversation that waits for an invitation.
# Whether somebody may invite is ConversationPolicy#invite_guest?; who is
# invited is Conversations::GuestInvitation.
module ConversationInvitationsHelper
  # Whether "An" offers to invite an address in `organisation`: the policy of a
  # new conversation there, asked under its tenant. The frame of the people is
  # drawn by that organisation's controller; the note of the form above the
  # organisations is drawn where no tenant is set. Never in the demo.
  def conversation_invite_allowed?(organisation)
    return false if organisation.nil? || Lalabase::Demo.enabled?

    ActsAsTenant.with_tenant(organisation) do
      ConversationPolicy.new(current_user, Conversation.new(organisation: organisation)).invite_guest?
    end
  end

  # The addresses a form carries (conversation[invite_emails][]), as the server
  # stores them, each once; anything that is no text is left out.
  def conversation_invited_addresses(values)
    Conversations::GuestInvitation.addresses(values[:invite_emails]).compact
  end
end
