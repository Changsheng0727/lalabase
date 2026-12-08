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

  # What lets "An" take an address as an invitation (Neo::PeopleFieldComponent,
  # addresses:): the field of the form, the addresses held already, the limits of
  # one write, the person's own addresses (never offered) and the words. The
  # field fills the address into `offer` and `remove` itself.
  def conversation_invite_field(invited)
    scope = 'views.organisations.conversations.invitations'
    token = Neo::PeopleFieldComponent::ADDRESS_TOKEN
    { name: 'conversation[invite_emails][]', values: invited,
      max: Conversations::GuestInvitation::MAX_ADDRESSES, max_length: Conversations::GuestInvitation::MAX_ADDRESS_LENGTH,
      own: [current_user.email, current_user.shown_email].compact.uniq,
      offer: t("#{scope}.offer", address: token), remove: t("#{scope}.remove", address: token),
      chip: t("#{scope}.chip"), full: t("#{scope}.full", count: Conversations::GuestInvitation::MAX_ADDRESSES) }
  end
end
