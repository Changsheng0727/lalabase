# frozen_string_literal: true

# Adds a person to a conversation ("+ Person" in its head).
#
# * Whoever reads the conversation may add (ConversationPolicy#add_participant?,
#   asked under the lock of the conversation row).
# * Only a person the form of a new conversation would offer the adder
#   (Conversations::Recipients: the active members they may see and the active
#   account admins). An id outside that list is refused like the id of
#   nobody: the answer tells nothing about who exists.
# * The newcomer reads everything written so far (the dialog says so) and
#   starts with nothing unread: their read mark stands at the system entry that
#   says they were added. An inbox row left from an earlier participation is
#   marked read, so it does not come back with old posts in its count; the next
#   message brings it back as for everybody.
# * A system entry names the adder and the newcomer by id (ConversationPost),
#   no message: it notifies nobody and takes nobody's conversation out of
#   their archive. The open pages are told after the commit and ask for it
#   through the read rule; its timeline answer redraws the people.
#
# Lock order: the conversation row, then the participant rows, then the
# newcomer's notification row.
#
# Adding by an address (a person without an account, or one the adder may not
# see) is a second way in and does not go through here: it sends an invitation
# for the conversation, and the person joins when it is accepted
# (Conversations::JoinByInvitation).
#
# `user:` is the person or the id a request named; either way it is looked up
# among the people offered, never taken as it came.
module Actors
  class AddConversationParticipant < BaseActor
    SYSTEM_EVENT = 'participant_added'

    def initialize(conversation:, user:, current_user:)
      super()
      @conversation = conversation
      @user = user
      @current_user = current_user
    end

    def record
      @entry
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        @conversation.lock!('FOR NO KEY UPDATE')
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).add_participant?

        newcomer = offered_person || refuse!(:invalid_recipient)
        refuse!(:already_participant) if @conversation.conversation_participants.exists?(user_id: newcomer.id)

        @entry = write_entry(newcomer)
        @conversation.conversation_participants.create!(
          organisation: @conversation.organisation, user: newcomer, added_by: current_user,
          last_read_position: @entry.position
        )
        read_left_row(newcomer)
      end
    end

    private

    def offered_person
      id = User.type_for_attribute(:id).cast(@user.respond_to?(:id) ? @user.id : @user)
      return unless id

      Conversations::Recipients.for(user: current_user, organisation: @conversation.organisation).find_by(id: id)
    end

    def write_entry(newcomer)
      entry = @conversation.conversation_posts.create!(
        organisation: @conversation.organisation, user: current_user, subject_user: newcomer,
        kind: 'system', system_event: SYSTEM_EVENT, origin: 'web'
      )
      @conversation.advance_last_post_at!(entry)
      entry
    end

    # A row of an earlier participation: read from here on, under its lock.
    # Found through the inbox rule, which the newcomer's row just written opens.
    def read_left_row(newcomer)
      row = Notification.readable(Notification.where(notifiable: @conversation, recipient_id: newcomer.id,
                                                     channel: Notifications::Constants::CHANNEL_IN_APP),
                                  newcomer, @conversation.organisation).first
      return unless row

      row.lock!
      row.mark_as_read!
    end

    def enqueue_jobs
      conversation_id = @conversation.id
      position = @entry.position
      organisation = @conversation.organisation
      enqueue_after_commit do
        Conversations::LiveSignal.call(conversation_id: conversation_id, position: position, organisation: organisation)
      end
    end

    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
