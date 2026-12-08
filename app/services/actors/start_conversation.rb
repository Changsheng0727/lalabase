# frozen_string_literal: true

module Actors
  # Starts a conversation in an organisation: the conversation, the creator's
  # participant row, one row per recipient, and the first message.
  #
  # The person must be an active member (ConversationPolicy#create?). At least
  # one recipient besides the creator. Recipients are looked up among the
  # people this person may write to (Conversations::Recipients: the active
  # members they may see, and the account admins), never taken as raw ids: an
  # id that is none of them refuses the whole conversation, the id of a member
  # they may not see exactly like the id of nobody. A project is a label, and
  # only a project the person can see may be named (policy_scope(Project)).
  #
  # The conversation row is locked as soon as it exists, before its
  # participants, as every write of a conversation locks it. The first message
  # is written by Actors::PostToConversation, the same step as every later
  # message, inside this transaction. origin is the door the first message
  # came through (ConversationPost::ORIGINS): `web` for the form, `token` for
  # a client over a token (API 1.20 conversations.create).
  #
  # The web form may also name addresses (invite_emails): each one is invited
  # into the conversation as a guest of the organisation
  # (Conversations::GuestInvitation), and an address counts as a recipient. The
  # invitations are taken (and an existing one locked) before the conversation
  # row exists and is locked: the block that saves and locks it runs inside the
  # service, in the order every write of an invitation keeps, and the link rows
  # follow the participants. A token never invites: the door of a token names
  # no addresses, and this actor reads them for the web alone.
  class StartConversation < BaseActor
    def initialize(organisation:, params:, current_user:, origin: 'web')
      super()
      @organisation = organisation
      @params = params.to_h.with_indifferent_access
      @current_user = current_user
      @origin = origin
    end

    def record
      @conversation
    end

    def perform
      ActsAsTenant.with_tenant(@organisation) do
        @conversation = Conversation.new(organisation: @organisation, creator: current_user, title: @params[:title])
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).create?

        invited = Conversations::GuestInvitation.invited_addresses(invite_emails, current_user: current_user)
        recipients = resolve_recipients(invited: invited.any?)
        @conversation.project = resolve_project
        Conversations::GuestInvitation.call(conversation: @conversation, emails: invited, current_user: current_user) do
          @conversation.save!
          @conversation.lock!('FOR NO KEY UPDATE')
          add_participants(recipients)
        end
        write_first_post
      end
    end

    private

    # Ids are compared in the form the database stores them (an id in capitals
    # or without hyphens is the same id); a value that is no id refuses.
    # An invited address counts as a recipient (invited:), so a conversation
    # may go to invitations alone.
    def resolve_recipients(invited:)
      uuid = Membership.type_for_attribute(:user_id)
      raw = Array(@params[:recipient_ids]).map(&:to_s).compact_blank
      ids = raw.map { |value| uuid.cast(value) }
      refuse!(:invalid_recipient) if ids.any?(&:nil?)
      ids = ids.uniq - [current_user.id]
      refuse!(:no_recipients) if ids.empty? && !invited
      return [] if ids.empty?

      members = Conversations::Recipients.for(user: current_user, organisation: @organisation).where(id: ids).to_a
      refuse!(:invalid_recipient) unless members.size == ids.size
      members
    end

    # The addresses the form names; none from any other door.
    def invite_emails
      @origin == 'web' ? @params[:invite_emails] : nil
    end

    def resolve_project
      id = @params[:project_id]
      return if id.blank?

      Pundit.policy_scope!(current_user, Project).find_by(id: id.to_s) || refuse!(:invalid_project)
    end

    # One insert for every row: the membership of each recipient was asked in
    # one query above, and the unique index on conversation and user holds the
    # rest.
    def add_participants(recipients)
      now = Time.current
      rows = [current_user, *recipients].map do |user|
        { organisation_id: @organisation.id, user_id: user.id,
          added_by_id: user == current_user ? nil : current_user.id, created_at: now, updated_at: now }
      end
      @conversation.conversation_participants.insert_all!(rows)
    end

    def write_first_post
      result = PostToConversation.call(conversation: @conversation, params: { body: @params[:body] },
                                       current_user: current_user, origin: @origin)
      raise ActorError.new(result.errors, code: result.code) unless result.success?
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
