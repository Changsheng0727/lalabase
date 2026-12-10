# frozen_string_literal: true

# The JSON of a conversation and of its posts for /api/v1 (API 1.18,
# conversations.list, conversations.show, conversations.posts): what a client
# that holds a token reads of a conversation its owner takes part in.
#
# It reads nothing of the conversations itself. Everything comes in as a value
# the caller got through the read rule (Conversation.visible_to): a row of
# Conversations::AcrossOrganisations, a conversation found through
# policy_scope(Conversation).with_people, a post of Conversations::Timeline.
# So no shape here can name a conversation the reader does not read.
#
# Texts are plain: the last message is the line of Conversations::LastMessages,
# a post is its plain mirror (plain_text_version). No HTML leaves here.
#
# A person is named through the answer's Api::V1::PersonRef: id, name and
# picture (API 1.27.0). The caller loads the pictures with the people
# (PersonRef#preload), as it loads everything else named here.
#
# Entry point: row
# Entry point: head
# Entry point: post
module Api
  module V1
    class ConversationsSerializer
      # One conversation as the list names it.
      #
      # @param row [Conversations::AcrossOrganisations::Row]
      def self.row(row, person_ref:)
        summary(id: row.id, title: row.title, organisation: row.organisation, people: row.people,
                last_post_at: row.last_post_at, last_message: row.last_message, unread: row.unread,
                person_ref: person_ref)
      end

      # One conversation as its own page names it: the fields of the list and
      # what only the conversation itself knows.
      #
      # @param conversation [Conversation] found through the read rule, with its people
      # @param project [Project, nil] the label, only when the reader may see that project
      # @param state [String] open, alone or frozen
      def self.head(conversation:, organisation:, project:, last_message:, unread:, read_position:, state:, person_ref:)
        summary(id: conversation.id, title: conversation.title, organisation: organisation, people: conversation.people,
                last_post_at: conversation.last_post_at, last_message: last_message, unread: unread,
                person_ref: person_ref)
          .merge(project: project && { id: project.id, name: project.name },
                 read_position: read_position, last_post_position: conversation.last_post_position, state: state)
      end

      # One post. A system entry has a key and no text; a message has a text and no key.
      #
      # @param post [ConversationPost]
      def self.post(post, person_ref:)
        {
          id: post.id,
          position: post.position,
          kind: post.kind,
          system_event: post.system_event,
          author: person(post.user, person_ref),
          created_at: post.created_at.iso8601,
          text: post.system? ? nil : post.plain_text_version,
          origin: post.origin
        }
      end

      def self.summary(id:, title:, organisation:, people:, last_post_at:, last_message:, unread:, person_ref:)
        {
          id: id,
          title: title,
          organisation: { id: organisation.id, name: organisation.name },
          people: people.map { |user| person(user, person_ref) },
          last_post_at: last_post_at.iso8601,
          last_message: last_message && { text: last_message.text, author: person(last_message.author, person_ref),
                                          own: last_message.own },
          unread: unread
        }
      end
      private_class_method :summary

      # An account as its id, name and picture; nil once the account was erased.
      def self.person(user, person_ref)
        user && person_ref.call(user)
      end
      private_class_method :person
    end
  end
end
