# frozen_string_literal: true

module Conversations
  # Writes the successor proposals an account admin made on the members page
  # (Organisations::ConversationSuccessionsController enqueues this and answers
  # at once): one per conversation of the organisation in which somebody reads
  # and is alone, for that person to accept or decline
  # (Actors::DecideConversationSuccessor). The admin's request does the same
  # work for no conversation and for five, so its answer tells nothing; this
  # job does the work that grows with them, and reports nothing back.
  #
  # 1. The switch of the organisation (Conversations.enabled_in?), the candidate
  #    (an active member whose role takes a seat) and the proposer (still an
  #    account admin there, ConversationSuccessorProposalPolicy) are asked
  #    again. Else nothing is written.
  # 2. The rows of the people who read and are alone come from
  #    ConversationAloneSpells.alone, the SQL the hourly sweep reads as well.
  # 3. Per row, in a transaction of its own, ConversationSuccessions.propose!:
  #    the conversation locked, then the participant row, then the open
  #    proposal, and the person asked again there. A row that fails is reported
  #    and the run goes on (anything but a lost database or queue raises outside
  #    production).
  # 4. After the commits ONE mail per person, ConversationMailer#successor_proposed,
  #    naming the conversations of this run. None for a conversation where
  #    Conversations::MailGate is shut (the person said "never", or muted it):
  #    the proposal stands all the same, and the notice shows it.
  #
  # A proposal is no post: no live signal. An open page shows it at its next draw.
  class SuccessorProposalJob < ApplicationJob
    queue_as :default

    def perform(organisation_id, candidate_id, proposer_id)
      organisation = Organisation.find_by(id: organisation_id)
      return unless organisation && Conversations.enabled_in?(organisation)

      ActsAsTenant.with_tenant(organisation) do
        candidate = Conversations::SuccessorCandidates.for(organisation: organisation).find_by(id: candidate_id)
        proposer = User.find_by(id: proposer_id)
        next unless candidate && proposer && ConversationSuccessorProposalPolicy.new(proposer, organisation).create?

        propose(organisation, candidate, proposer)
      end
    end

    private

    def propose(organisation, candidate, proposer)
      ConversationAloneSpells.alone(organisation_id: organisation.id).group_by(&:user_id).each_value do |group|
        user = group.first.user
        proposed = group.filter_map do |row|
          reporting(participant_id: row.id) do
            ApplicationRecord.transaction { ConversationSuccessions.propose!(row, candidate: candidate, proposer: proposer) }
          end
        end
        mail(user, organisation, candidate, proposer, proposed)
      end
    end

    # What the mail says of each conversation, as values: the mailer reads no
    # conversation. The ones MailGate keeps quiet are left out.
    def mail(user, organisation, candidate, proposer, conversations)
      mailed = conversations.select { |conversation| MailGate.open?(conversation: conversation, user: user) }
                            .map { |conversation| mailed(conversation, user) }
      return if mailed.empty?

      ConversationMailer.with(user: user, organisation: organisation, conversations: mailed,
                              candidate: candidate, proposer: proposer).successor_proposed.deliver_later
    rescue *MailJob::UNREACHABLE, ActiveJob::EnqueueError => e
      report(e, organisation_id: organisation.id, user_id: user.id)
    end

    def mailed(conversation, user)
      {
        'id' => conversation.id,
        'title' => conversation.title,
        'people_ids' => conversation.conversation_participants.order(:created_at, :id).pluck(:user_id) - [user.id]
      }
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
      Rails.error.report(error, handled: true, severity: :warning, source: 'conversations.successor_proposal_job',
                                context: context)
      nil
    end
  end
end
