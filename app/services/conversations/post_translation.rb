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
# * A per-post, per-language advisory lock covers the cache miss. Readers who
#   arrive while another translation runs see its committed result on their turn.
#   Access is checked again after waiting and after the provider responds.
#
# Entry point: .call(post:, user:, recipient:) returns a Translations::Draft::Result.
module Conversations
  class PostTranslation
    def self.call(post:, user:, recipient:)
      new(post: post, user: user, recipient: recipient).call
    end

    def initialize(post:, user:, recipient:)
      @post = post
      @user = user
      @recipient = recipient.to_s
    end

    def call
      kept = @post.translation_into(language)
      return translated(kept) if kept

      @post.with_translation_lock(language) do
        ApplicationRecord.uncached { translate_if_missing }
      end
    end

    private

    def translate_if_missing
      post = readable_post
      kept = post.translation_into(language)
      return translated(kept) if kept

      result = Translations::Draft.call(organisation: post.organisation, user: @user,
                                        text: post.plain_text_version.to_s, target: language, expected_recipient: @recipient)
      return result unless result.ok?

      readable_post.keep_translation!(language: language, text: result.text)
      translated(readable_post.translation_into(language))
    end

    def readable_post
      ConversationPost.visible_to(@user).find(@post.id)
    end

    def language
      @user.language_preference
    end

    def translated(text)
      Translations::Draft::Result.new(status: :ok, text: text, availability: nil)
    end
  end
end
