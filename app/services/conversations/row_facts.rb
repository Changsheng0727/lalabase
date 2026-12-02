# frozen_string_literal: true

# What a row of an inbox list says about the conversation it reports, read when the list
# is drawn, for the person who reads it: the conversation's title or the others in it, and
# its last message with its author. { conversation_id => Fact } for the conversation rows
# among `notifications`.
# Entry point: call
#
# Only through the read rule: the conversations through Conversation.visible_to (with
# their people, Conversation.with_people, behind the rule), the last message through
# ConversationPost.visible_to. A conversation the person no longer reads has no fact, and
# its row draws as without one (by its event). Nothing of the conversation is stored on
# the row. Only rows of an organisation in which conversations are on count
# (Conversations.enabled_in?, asked of the row's organisation, which the lists preload): a
# row of an organisation that is off has no fact, and nothing is read for it; with every
# organisation off nothing is read at all.
#
# The cost is fixed per organisation, never per row: the rows are grouped by their
# organisation (only the person's active organisations count), and each organisation is
# read once under its own tenant (ActsAsTenant.with_tenant), so this works from inside the
# tenant-free read of the inbox above the organisations too.
module Conversations
  class RowFacts
    # title: the conversation's own, or nil. others: the people in it but the reader.
    # last_line: the newest message, cut to ConversationPost::LAST_LINE_LENGTH with "…", or
    # nil when there is none. own: the reader wrote it.
    Fact = Data.define(:title, :others, :last_line, :last_author, :own)

    def self.call(user:, notifications:)
      new(user: user, notifications: notifications).call
    end

    def initialize(user:, notifications:)
      @user = user
      @notifications = notifications
    end

    def call
      return {} unless @user

      ids_by_organisation = conversation_ids_by_organisation
      return {} if ids_by_organisation.empty?

      Conversations.organisations_for(@user).where(id: ids_by_organisation.keys).each_with_object({}) do |organisation, facts|
        facts.merge!(conversations_in_organisation(organisation, ids_by_organisation.fetch(organisation.id)))
      end
    end

    private

    # By the row's type, never through its subject; only rows of an organisation that is on.
    def conversation_ids_by_organisation
      Array(@notifications.to_a)
        .select { |row| row.notifiable_type == Notification::CONVERSATION_TYPE && Conversations.enabled_in? { row.organisation } }
        .group_by(&:organisation_id)
        .transform_values { |rows| rows.map(&:notifiable_id).uniq }
    end

    # Named so the loop per organisation has its own frame in the Prosopite stack
    # (spec/support/prosopite.rb): bounded by the organisations of the rows.
    def conversations_in_organisation(organisation, ids)
      ActsAsTenant.with_tenant(organisation) do
        conversations = Conversation.visible_to(@user).with_people.where(id: ids).to_a
        next {} if conversations.empty?

        lines = ConversationPost.visible_to(@user).newest_messages(conversations.map(&:id))
                                .preload(:user).index_by(&:conversation_id)
        conversations.to_h { |conversation| [conversation.id, fact(conversation, lines[conversation.id])] }
      end
    end

    def fact(conversation, line)
      Fact.new(title: conversation.title.presence,
               others: conversation.people.reject { |person| person.id == @user.id },
               last_line: cut(line&.last_line.presence),
               last_author: line&.user,
               own: line.present? && line.user_id == @user.id)
    end

    # A line longer than LAST_LINE_LENGTH (the database hands one character more) ends in
    # "…" where it was cut, so a cut line never reads as the whole message. The cut falls
    # between characters as the reader sees them (grapheme clusters: a flag, a joined
    # emoji, a letter with its accent), never inside one; the lengths count code points,
    # as the database does.
    def cut(text)
      return text unless text && text.length > ConversationPost::LAST_LINE_LENGTH

      kept = +''
      text.each_grapheme_cluster do |character|
        break if kept.length + character.length > ConversationPost::LAST_LINE_LENGTH - 1

        kept << character
      end
      "#{kept}…"
    end
  end
end
