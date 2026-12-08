# frozen_string_literal: true

# Invites people by address into a conversation, as guests of its organisation:
# somebody without an account (or with one the inviter cannot see) is answered
# in a conversation by inviting them, and takes part from the moment they
# accept (Actors::AcceptInvitation, Conversations::JoinByInvitation). Also sends
# such an invitation again in one conversation ("Erneut einladen",
# Actors::ResendConversationInvitation).
#
#   Conversations::GuestInvitation.call(conversation:, emails:, current_user:) do
#     # ... save and lock the conversation ...
#   end
#   Conversations::GuestInvitation.call(conversation:, current_user:, renewing: row)
#
# A write in two steps around its caller's block, inside the caller's transaction
# (it refuses to run outside one: its locks are the transaction's, and the mail
# waits for the commit). The block is where the caller saves and locks the
# conversation, so every write of an invitation keeps one lock order: the
# addresses (a transaction advisory lock each, in their order), the invitation
# rows, the conversation row (the block), then the rows that link them. The
# acceptance locks the invitation and then each conversation it was sent for.
#
# Who may: ConversationPolicy#invite_guest? (a new conversation: whoever may
# start it; one that exists: whoever reads it; in both cases only while the
# inviter's own role takes a seat). Never in the demo.
#
# One guest invitation (Role.guest_for) per address and organisation while it
# can be accepted: a person invited into two conversations joins both with one
# acceptance and gets one mail. An address that has one gets it linked here,
# without a mail; any other gets a new one, whose mail goes after the outermost
# commit (Conversations::InvitationMails: it names the inviter and the
# organisation, nothing of the conversation). An invitation that expired, or
# whose role an admin changed on the members page, is not taken again.
#
# The period of an invitation runs per conversation (ConversationInvitation#sent_at).
# Linked here, an invitation the address had runs its period here from now, like
# a new one: the line of this conversation says nothing of another conversation
# that invited the address. The invitation's own sent_at moves with it, so its
# token works while one of its periods runs.
#
# Sending again (`renewing:`, the row of this conversation; nothing happens while
# its period runs): the address gets the invitation it can accept in the
# organisation, linked here in place of the row (another conversation invited it
# since), else the row's own invitation, its period here starting again (one that
# was accepted through another conversation meanwhile, or whose role an admin
# changed on the members page: a new one). A row that waits for nobody any more
# (accepted while its period here ran) is sent nothing. The other
# conversations it was sent for keep their own period, so nothing sent here brings
# the address into a conversation where nobody sent it again. The mail goes in
# every case: somebody asked for it.
#
# The answer is the same for every address: whether an account with it exists,
# and whether it belongs to a member, is never looked up here. An active member
# who accepts joins and keeps their role (Actors::AcceptInvitation). The person
# who invites is current_user, as in an actor; their own address is left out, as
# their own id is from the recipients, and is sent nothing again by them either.
module Conversations
  class GuestInvitation
    # At most this many addresses in one write: each one is a mail to an
    # address nobody has confirmed.
    MAX_ADDRESSES = 10
    # The longest address taken. The form reads it too (lib/conversation_invite.js).
    MAX_ADDRESS_LENGTH = 255

    def self.call(conversation:, current_user:, emails: [], renewing: nil, &)
      new(conversation: conversation, current_user: current_user, emails: emails, renewing: renewing).call(&)
    end

    # The addresses a form or a caller sent, as they will be stored: text only,
    # without the blanks around them, in lower case, each once. Anything that is
    # no text is kept as nil and refused by #call.
    def self.addresses(emails)
      Array(emails).map { |value| value.is_a?(String) ? value.strip.downcase : nil }
                   .reject { |value| value == '' }.uniq
    end

    # The addresses a write by `current_user` invites: as stored, their own
    # (login or shown) left out.
    def self.invited_addresses(emails, current_user:)
      addresses(emails) - current_user.own_email_addresses
    end

    # Whether `address` is one of `current_user`'s own (login or shown,
    # User#own_email_addresses): nobody invites themselves, in a new conversation
    # or by sending an invitation again.
    def self.own_address?(address, current_user:)
      current_user.own_email_addresses.include?(address.to_s.strip.downcase)
    end

    # The shape of URI::MailTo::EMAIL_REGEXP and a dot behind the @ (an address
    # mail can reach), at most MAX_ADDRESS_LENGTH characters.
    # lib/conversation_invite.js offers nothing else in the form.
    def self.valid_address?(address)
      address.is_a?(String) && address.length <= MAX_ADDRESS_LENGTH && address.match?(URI::MailTo::EMAIL_REGEXP) &&
        address.split('@', 2).last.include?('.')
    end

    def initialize(conversation:, current_user:, emails: [], renewing: nil)
      @conversation = conversation
      @organisation = conversation.organisation
      @inviter = current_user
      @renewing = renewing
      # Sent again, the row's address; never one of the sender's own, and none for an
      # invitation withdrawn since its row was found: it sends nothing then.
      @addresses = self.class.invited_addresses(renewing ? Array(renewing.invitation&.normalized_email) : emails,
                                                current_user: current_user)
      @links = []
      @replaced = nil
      @mail = []
      @mailed = []
    end

    # The addresses this write invites, as stored (the inviter's own left out).
    attr_reader :addresses

    # The invitations whose mail this write put on its way (after the commit).
    attr_reader :mailed

    # The invitations this write linked to the conversation.
    def invitations
      @links.map(&:first)
    end

    def call
      raise ArgumentError, "#{self.class.name} writes inside its caller's transaction" unless
        Invitation.connection.transaction_open?

      prepare
      yield if block_given?
      link!
      self
    end

    private

    def prepare
      return if @addresses.empty?

      refuse!(:invitations_unavailable) if Lalabase::Demo.enabled?
      refuse!(:forbidden) unless ConversationPolicy.new(@inviter, @conversation).invite_guest?
      refuse!(:too_many_invitations, count: MAX_ADDRESSES) if @addresses.size > MAX_ADDRESSES
      refuse!(:invalid_invitation) unless @addresses.all? { |address| self.class.valid_address?(address) }

      ActsAsTenant.with_tenant(@organisation) do
        hold_addresses
        # The moment of this write, taken once it holds the addresses: one that waited
        # there behind another write never sets an invitation back behind the rows
        # that write gave it (an invitation's sent_at is the newest of its rows').
        @now = Time.current
        @renewing ? take_for_renewal : take_for_addresses
      end
    end

    # For each address: the invitation it can accept here, its period running
    # from now and no mail, or a new one with a mail.
    def take_for_addresses
      open = reusable_by_address(locked_invitations)
      restart(open.values)
      @links = @addresses.map { |address| [open[address] || invite_as_guest(address), @inviter.id] }
    end

    # The row of this conversation is read again under the lock of its address and
    # of its invitation (a row never changes its invitation: one that is replaced
    # goes): a second click that waited there finds it renewed or replaced, and one
    # that waited on an acceptance which joined this conversation finds it waiting
    # for nobody (Conversation#waiting_invitations). Both send nothing. The row keeps
    # the person who invited: the one who sends it again sees the line as before,
    # and is named in the mail.
    #
    # The row's own invitation is sent again only while it is still a guest's: one
    # whose role an admin changed on the members page is not, and its mail would
    # say "as a guest" over a role the person sending it never named. The address
    # gets a new one then, as a new conversation would give it.
    def take_for_renewal
      locked = locked_invitations(also: @renewing.invitation_id)
      row = @conversation.waiting_invitations.find_by(id: @renewing.id)
      invitation = row && locked.find { |each| each.id == row.invitation_id }
      return if invitation.nil? || running?(row, invitation)

      target = reusable_by_address(locked)[@addresses.first] || (invitation if renewable?(invitation))
      if target
        restart([target])
        @mail << target
      else
        target = invite_as_guest(@addresses.first)
      end
      @replaced = row unless target.id == row.invitation_id
      @links = [[target, row.added_by_id]]
    end

    # One row per invitation, in one statement; a row that stands already gets
    # its period here started again. The row a renewal replaces goes first. The
    # mails of this write go after the outermost commit.
    def link!
      return if @links.empty?
      raise ArgumentError, 'the conversation is not saved' unless @conversation.persisted?

      rows = @links.map do |invitation, added_by_id|
        { organisation_id: @organisation.id, conversation_id: @conversation.id, invitation_id: invitation.id,
          added_by_id: added_by_id, sent_at: @now, created_at: @now, updated_at: @now }
      end
      ActsAsTenant.with_tenant(@organisation) do
        @replaced&.delete
        @conversation.conversation_invitations.upsert_all(
          rows, unique_by: :index_conversation_invitations_on_conversation_and_invitation, update_only: %i[sent_at]
        )
      end
      mail_after_commit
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
    # here (and the one a renewal names, `also`), locked in one statement in id
    # order, before any conversation is.
    def locked_invitations(also: nil)
      redeemable = Invitation.redeemable.where(conversation_only: true, role_id: guest_role.id)
                             .addressed_to_any(@addresses)
      scope = Invitation.where(id: redeemable.select(:id))
      scope = scope.or(Invitation.where(id: also)) if also
      scope.order(:id).lock.to_a
    end

    # The newest invitation of each address that can be taken again: a guest
    # one for conversations, still redeemable. One whose role an admin changed
    # meanwhile (the members page can, while it is pending) is not a guest's
    # any more: the chip and the mail say "as a guest".
    def reusable_by_address(invitations)
      invitations.select { |each| reusable?(each) }.group_by(&:normalized_email)
                 .transform_values { |list| list.max_by { |each| [each.sent_at, each.id] } }
    end

    def reusable?(invitation)
      guest_invitation?(invitation) && redeemable?(invitation)
    end

    # The row's own invitation, sent again after its period ended: still a
    # guest's, and not accepted.
    def renewable?(invitation)
      guest_invitation?(invitation) && !invitation.accepted?
    end

    def guest_invitation?(invitation)
      invitation.conversation_only? && invitation.role_id == guest_role.id
    end

    def redeemable?(invitation)
      !invitation.accepted? && !invitation.out_of_date?
    end

    # The row's period here runs and its invitation can be accepted, as read
    # under the lock (ConversationInvitation#running?, on the locked invitation).
    def running?(row, invitation)
      row.expires_at.future? && redeemable?(invitation)
    end

    # The period of these invitations starts again now, in one statement: each is
    # linked by this write, and its token works while one of its periods runs.
    def restart(invitations)
      return if invitations.empty?

      # Never back: another write may have stamped a row on a server whose clock runs
      # ahead, and the invitation's sent_at is the newest of its rows'.
      Invitation.where(id: invitations.map(&:id))
                .update_all(['sent_at = GREATEST(sent_at, ?), updated_at = ?', @now, @now])
      invitations.each { |each| each.sent_at = [each.sent_at, @now].compact.max }
    end

    # One per new address, with the model's validations and its token: bounded
    # by MAX_ADDRESSES (spec/support/prosopite.rb names it).
    def invite_as_guest(address)
      Invitation.create!(organisation: @organisation, email: address, inviter: @inviter, role: guest_role,
                         conversation_only: true, sent_at: @now, locale: I18n.locale.to_s)
                .tap { |invitation| @mail << invitation }
    end

    # A custom role that holds the reserved name stops the invitation: it is
    # never given in place of the guest role.
    def guest_role
      @guest_role ||= Role.guest_for(@organisation)
    rescue Role::GuestTitleTaken
      refuse!(:guest_role_taken)
    end

    def mail_after_commit
      @mailed = @mail
      @mail = []
      return if @mailed.empty?

      invitations = @mailed
      inviter = @inviter
      organisation = @organisation
      ActiveRecord.after_all_transactions_commit do
        Conversations::InvitationMails.call(invitations: invitations, inviter: inviter, organisation: organisation)
      end
    end

    def refuse!(code, **values)
      raise Actors::ActorError.new(I18n.t("services.actors.conversations.#{code}", **values), code: code)
    end
  end
end
