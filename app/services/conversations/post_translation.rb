# frozen_string_literal: true

# A message of a conversation in the language of its reader: the translation
# kept at the message, or a new one that is kept from then on. Behind the
# "Übersetzen" link at a message somebody else wrote.
#
# * The language is the reader's own (users.language_preference), never one a
#   request names.
# * A kept translation is answered as it is: no provider is asked, nothing is
#   booked. It is the same text for every reader of that language.
# * Without one, the plain text of the message goes to the AI of the
#   conversation's organisation through Translations::Draft (the one translator:
#   its gate, its cap, its usage row), on this reader's click and never by
#   itself. Since 2026-12-06 this is the second way a text of a conversation
#   reaches a provider, beside the writer's own draft.
# * The provider is asked outside any lock. Two readers who ask at the same
#   moment are both answered the translation that was kept first
#   (ConversationPost#keep_translation!); the second call was paid for.
#
# The post is handed in, found by the caller THROUGH the read rule
# (ConversationPost.visible_to): this service asks no right and names no model.
# A system entry has no text and is answered :blank.
#
# Entry point: .call(post:, user:) returns a Translations::Draft::Result.
module Conversations
  class PostTranslation
    def self.call(post:, user:)
      new(post: post, user: user).call
    end

    def initialize(post:, user:)
      @post = post
      @user = user
    end

    def call
      kept = @post.translation_into(language)
      return translated(kept) if kept

      result = Translations::Draft.call(organisation: @post.organisation, user: @user,
                                        text: @post.plain_text_version.to_s, target: language)
      return result unless result.ok?

      translated(@post.keep_translation!(language: language, text: result.text))
    end

    private

    def language
      @user.language_preference
    end

    def translated(text)
      Translations::Draft::Result.new(status: :ok, text: text, availability: nil)
    end
  end
end
