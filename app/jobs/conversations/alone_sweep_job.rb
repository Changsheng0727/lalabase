# frozen_string_literal: true

module Conversations
  # Somebody who is left alone in a conversation (nobody else reads it, and no
  # invitation into it waits for somebody else: Conversation#state_for) gets
  # ONE mail per spell, from this job, every INTERVAL (config/recurring.yml).
  # A recurring job and not a step of the writers: an invitation that expires
  # writes nothing, and a deactivation writes nothing either. The price is a
  # mail up to an hour late.
  #
  # 1. Leftovers: participant rows whose person has no membership row in the
  #    organisation any more (ConversationLeftovers) end through the step of the
  #    end of a membership (ConversationParticipationRelease), under the
  #    account lock a removal takes first. The switch is not asked: who reads is
  #    a rule of the data.
  # 2. Nobody reads: a conversation nobody reads any more gets the mark
  #    frozen_at, the time of this run, and one somebody reads again loses it
  #    (ConversationFrozenMarks, asked again under the lock of the conversation
  #    row). After the leftovers, whose end can leave a conversation without a
  #    reader. The switch is not asked either, and the mark opens and refuses
  #    nothing: it only says since when.
  # 3. Spells that ended: a marked row (alone_notified_at) beside whom somebody
  #    reads again, or whom an invitation waits for, loses the mark.
  # 4. Spells that began: an unmarked row of somebody who reads the
  #    conversation and is alone in it is marked, and after the commit ONE mail
  #    per person and organisation names the conversations of this run
  #    (ConversationMailer#left_alone). Marked without a mail where
  #    Conversations::MailGate is shut for it (the person said "never", or
  #    muted it), and where the person began the spell themselves (the newest
  #    entry about the people is their own removal of somebody).
  #
  # Steps 3 and 4 look at the organisations in which conversations are on
  # (Conversations.enabled_in?), and at no other. Every row is asked again
  # under the lock of its conversation, then of the row
  # (ConversationAloneSpells.mark!, .clear!): two runs at once mark a row once
  # and send one mail. The job is the one writer of alone_notified_at and of
  # frozen_at. A spell that ends and begins again between two runs keeps its
  # mark and gets no second mail.
  #
  # Every step takes at most BATCH rows; the next run takes the rest. A unit
  # that fails is reported and the run goes on (anything but a lost database or
  # queue raises outside production); an enqueue of the mail that fails after
  # the commit is reported and not tried again: the mark stands.
  class AloneSweepJob < ApplicationJob
    queue_as :default

    INTERVAL = 1.hour
    BATCH = 500

    def perform
      end_leftovers
      clear_frozen_marks
      set_frozen_marks
      organisation_ids = ConversationAloneSpells.organisations.select { |organisation| Conversations.enabled_in?(organisation) }
                                                .map(&:id)
      return if organisation_ids.empty?

      clear_ended_spells(organisation_ids)
      mark_begun_spells(organisation_ids)
    end

    private

    def end_leftovers
      ConversationLeftovers.owners(limit: BATCH).each do |organisation, user_id|
        reporting(organisation_id: organisation.id, user_id: user_id) do
          ApplicationRecord.transaction do
            PersonalDataErasure.lock_account(user_id, shared: true)
            next if Membership.exists?(user_id: user_id, organisation_id: organisation.id)

            ConversationParticipationRelease.release(organisation: organisation, user_id: user_id)
          end
        end
      end
    end

    def clear_frozen_marks
      ConversationFrozenMarks.ended(limit: BATCH).each do |conversation|
        reporting(conversation_id: conversation.id) do
          ActsAsTenant.with_tenant(conversation.organisation) do
            ApplicationRecord.transaction { ConversationFrozenMarks.clear!(conversation) }
          end
        end
      end
    end

    def set_frozen_marks
      ConversationFrozenMarks.begun(limit: BATCH).each do |conversation|
        reporting(conversation_id: conversation.id) do
          ActsAsTenant.with_tenant(conversation.organisation) do
            ApplicationRecord.transaction { ConversationFrozenMarks.mark!(conversation) }
          end
        end
      end
    end

    def clear_ended_spells(organisation_ids)
      ConversationAloneSpells.ended(organisation_ids: organisation_ids, limit: BATCH).each do |row|
        reporting(participant_id: row.id) do
          ActsAsTenant.with_tenant(row.conversation.organisation) do
            ApplicationRecord.transaction { ConversationAloneSpells.clear!(row) }
          end
        end
      end
    end

    def mark_begun_spells(organisation_ids)
      rows = ConversationAloneSpells.begun(organisation_ids: organisation_ids, limit: BATCH)
      rows.group_by { |row| [row.organisation_id, row.user_id] }.each_value do |group|
        reporting(organisation_id: group.first.organisation_id, user_id: group.first.user_id) do
          spell = mark_spell(group)
          mail(group.first.user, group.first.conversation.organisation, spell) if spell.any?
        end
      end
    end

    # The conversations of one person in one organisation, in the order of
    # their ids, in one transaction. Returns what the mail says of each
    # conversation it names.
    def mark_spell(group)
      user = group.first.user
      ActsAsTenant.with_tenant(group.first.conversation.organisation) do
        ApplicationRecord.transaction do
          group.sort_by(&:conversation_id).filter_map do |row|
            conversation = ConversationAloneSpells.mark!(row)
            mailed(conversation, user) if conversation
          end
        end
      end
    end

    # What the mail says of one conversation, as values: the mailer reads no
    # conversation. Nil where the conversation is marked without a mail: the
    # person's own removal of the last other one left them alone
    # (Conversation#departure_that_left_alone), or MailGate is shut. The people
    # are ids, in the order of the head (Conversation#people), without loading
    # an account: the mailer reads them once for the whole mail.
    def mailed(conversation, user)
      left = conversation.departure_that_left_alone(user)
      return nil if own_removal?(left, user)
      return nil unless MailGate.open?(conversation: conversation, user: user)

      {
        'id' => conversation.id,
        'title' => conversation.title,
        'people_ids' => conversation.conversation_participants.order(:created_at, :id).pluck(:user_id) - [user.id],
        'departed_id' => left&.subject_user_id,
        'unread' => conversation.unread_by_others_count(user)
      }
    end

    def own_removal?(left, user)
      left&.system_event == Actors::RemoveConversationParticipant::SYSTEM_EVENT && left.user_id == user.id
    end

    def mail(user, organisation, conversations)
      ConversationMailer.with(user: user, organisation: organisation, conversations: conversations).left_alone.deliver_later
    rescue *MailJob::UNREACHABLE, ActiveJob::EnqueueError => e
      report(e, organisation_id: organisation.id, user_id: user.id)
    end

    def reporting(**context)
      yield
    rescue *MailJob::UNREACHABLE => e
      report(e, **context)
    rescue StandardError => e
      raise if Rails.application.config.x.actors.reraise_unexpected

      report(e, **context)
    end

    def report(error, **context)
      Rails.error.report(error, handled: true, severity: :warning, source: 'conversations.alone_sweep_job', context: context)
      nil
    end
  end
end
