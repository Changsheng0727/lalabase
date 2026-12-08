# frozen_string_literal: true

# Invites people by address into a conversation, as guests of its organisation:
# somebody without an account (or with one the inviter cannot see) is answered
# in a conversation by inviting them, and takes part from the moment they
# accept (Actors::AcceptInvitation, Conversations::JoinByInvitation).
#
# Two steps, both inside the caller's transaction, because of the lock order
# every write of an invitation keeps: the invitation row first, then the
# conversation row (the acceptance locks the invitation and then each
# conversation it was sent for). So
#
#   invitations = Conversations::GuestInvitation.prepare(conversation:, emails:, current_user:)
#   # ... lock the conversation (or save and lock a new one) ...
#   invitations.link!(conversation)
#
# `prepare` asks ConversationPolicy#invite_guest? (a new conversation: whoever
# may start it; one that exists: whoever reads it; in both cases only while the
# inviter's own role takes a seat), reads the addresses, holds each of them for
# the rest of the transaction (one write at a time per address and
# organisation), and for each one takes the invitation it will link: the
# redeemable guest invitation for conversations that the address already has in
# the organisation, locked and linked as it stands (neither its period nor a
# mail starts again: the address holds a link that works, and a member starting
# conversation after conversation with it would otherwise mail it each time), or
# a new one with the guest role (Role.guest_for). One invitation per address and
# organisation while it can be accepted: a person invited into two
# conversations joins both with one acceptance. An invitation that expired, or
# whose role was changed on the members page, is not taken again; the address
# gets a new one (an expired one is sent again by "Erneut einladen",
# Actors::ResendConversationInvitation).
# `link!` writes the link rows (conversation_invitations) and has the mail of
# each new invitation sent after the outermost commit
# (Conversations::InvitationMails). The mail names the inviter and the
# organisation, and nothing of the conversation.
#
# Lock order: the addresses (advisory, in their order), then the invitation
# rows, then the conversation row.
#
# The answer is the same for every address: whether an account with it exists,
# and whether it belongs to a member, is never looked up here. An active member
# who accepts joins and keeps their role (Actors::AcceptInvitation). The
# person who invites is current_user, as in an actor; their own address is left
# out, as their own id is from the recipients.
#
# Entry point: prepare
module Conversations
  class GuestInvitation
    # At most this many addresses in one write: each one is a mail to an
    # address nobody has confirmed.
    MAX_ADDRESSES = 10

    attr_reader :invitations

    def self.prepare(conversation:, emails:, current_user:)
      new(conversation: conversation, emails: emails, current_user: current_user).tap(&:prepare)
    end

    # The addresses a form or a caller sent, as they will be stored: text only,
    # without the blanks around them, in lower case, each once. Anything that is
    # no text is kept as nil and refused by #prepare.
    def self.addresses(emails)
      Array(emails).map { |value| value.is_a?(String) ? value.strip.downcase : nil }
                   .reject { |value| value == '' }.uniq
    end

    def initialize(conversation:, emails:, current_user:)
      @conversation = conversation
      @organisation = conversation.organisation
      @inviter = current_user
      own = [current_user.email, current_user.shown_email].map { |each| each.to_s.strip.downcase }
      @addresses = self.class.addresses(emails) - own
      @invitations = []
      @made = []
    end

    # The addresses this write invites, as stored (the inviter's own, login or
    # shown, left out).
    attr_reader :addresses

    def prepare
      return self if @addresses.empty?

      refuse!(:invitations_unavailable) if Lalabase::Demo.enabled?
      refuse!(:forbidden) unless ConversationPolicy.new(@inviter, @conversation).invite_guest?
      refuse!(:too_many_invitations, count: MAX_ADDRESSES) if @addresses.size > MAX_ADDRESSES
      refuse!(:invalid_invitation) unless @addresses.all? { |address| valid_address?(address) }

      ActsAsTenant.with_tenant(@organisation) do
        hold_addresses
        open = redeemable_by_address
        @invitations = @addresses.map { |address| open[address] || invite_as_guest(address) }
      end
      self
    end

    # One link row per invitation, in one statement; one that stands already
    # stays as it is (the unique index on conversation and invitation). The
    # rows are what ConversationInvitation validates by construction: every
    # invitation here is one for conversations of this organisation, and so is
    # the conversation. The mails of the invitations this write made go after
    # the outermost commit, each in the language of its invitation, naming the
    # person who invited.
    def link!(conversation)
      return if @invitations.empty?
      raise ArgumentError, 'the conversation is not of the organisation invited into' unless
        conversation.organisation_id == @organisation.id

      now = Time.current
      rows = @invitations.map do |invitation|
        { organisation_id: @organisation.id, invitation_id: invitation.id, added_by_id: @inviter.id,
          created_at: now, updated_at: now }
      end
      ActsAsTenant.with_tenant(@organisation) do
        conversation.conversation_invitations.insert_all(rows, unique_by: :index_conversation_invitations_on_conversation_and_invitation)
      end
      mail_after_commit
    end

    private

    BLANKS = " \t\n\v\f\r"
    private_constant :BLANKS

    # The shape of URI::MailTo::EMAIL_REGEXP and a dot behind the @ (an address
    # mail can reach), at most 255 characters. lib/conversation_invite.js offers
    # nothing else in the form.
    def valid_address?(address)
      address.is_a?(String) && address.length <= 255 && address.match?(URI::MailTo::EMAIL_REGEXP) &&
        address.split('@', 2).last.include?('.')
    end

    # One write at a time per address of this organisation, until the
    # transaction ends: a second write that names an address waits here and
    # then finds the invitation the first one made, where without it both
    # found none and the address got two invitations and two mails. In the
    # order of the addresses, so two writes never wait on each other, and
    # before any invitation or conversation row is locked. The key names the
    # organisation and the address and is a bind.
    def hold_addresses
      @addresses.sort.each do |address|
        Invitation.connection.select_value(
          'SELECT 1 FROM pg_advisory_xact_lock(hashtextextended($1, 0))', 'Conversation invitation address lock',
          ["conversation_invitations:#{@organisation.id}:#{address}"]
        )
      end
    end

    # The guest invitations for conversations these addresses can still accept
    # here, the newest of each address, locked (in id order) before any
    # conversation is, and taken as they stand. One whose role an admin changed
    # meanwhile (the members page can, while it is pending) is not a guest's
    # any more: the chip and the mail say "as a guest".
    def redeemable_by_address
      found = Invitation.redeemable.where(conversation_only: true, role_id: guest_role.id)
                        .where('LOWER(BTRIM(email, ?)) IN (?)', BLANKS, @addresses).order(:id).lock.to_a
      found.group_by(&:normalized_email).transform_values { |list| list.max_by { |each| [each.sent_at, each.id] } }
    end

    # One per new address, with the model's validations and its token: bounded
    # by MAX_ADDRESSES (spec/support/prosopite.rb names it).
    def invite_as_guest(address)
      Invitation.create!(organisation: @organisation, email: address, inviter: @inviter, role: guest_role,
                         conversation_only: true, sent_at: Time.current, locale: I18n.locale.to_s)
                .tap { |invitation| @made << invitation }
    end

    # A custom role that holds the reserved name stops the invitation: it is
    # never given in place of the guest role.
    def guest_role
      @guest_role ||= Role.guest_for(@organisation)
    rescue Role::GuestTitleTaken
      refuse!(:guest_role_taken)
    end

    # Once per write: a second link! of the same write sends nothing again.
    def mail_after_commit
      made = @made
      @made = []
      return if made.empty?

      inviter = @inviter
      organisation = @organisation
      ActiveRecord.after_all_transactions_commit do
        Conversations::InvitationMails.call(invitations: made, inviter: inviter, organisation: organisation)
      end
    end

    def refuse!(code, **values)
      raise Actors::ActorError.new(I18n.t("services.actors.conversations.#{code}", **values), code: code)
    end
  end
end
