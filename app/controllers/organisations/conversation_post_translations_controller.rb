# frozen_string_literal: true

module Organisations
  # The door behind "Übersetzen" at a message somebody else wrote: the message
  # in the language of its reader, as JSON. Behind the switch like the
  # conversations themselves (ConversationsSwitch).
  #
  # The request identifies the post and echoes the disclosed provider key.
  # The server chooses the text and target language. It finds the conversation
  # through policy_scope and the post through ConversationPost.visible_to, so a
  # message somebody does not read, or no longer reads, answers 404 like one
  # that does not exist, and no provider hears of it. A system entry has no text
  # to translate and is not found either.
  #
  # The first reader who asks has the message translated by the organisation's
  # AI; the translation is kept at the message, and every later reader of that
  # language gets it without a provider (Conversations::PostTranslation). The
  # page usually holds a kept translation already and asks nothing.
  #
  # How the answer is worded is TranslationAnswer's, shared with the draft's door.
  class ConversationPostTranslationsController < BaseController
    include ConversationsSwitch
    include TranslationAnswer

    before_action :set_conversation
    before_action :set_post

    def create
      authorize @conversation, :show?

      result = ::Conversations::PostTranslation.call(post: @post, user: current_user, recipient: params[:recipient])
      render_translation result, language: current_user.language_preference
    end

    private

    def set_conversation
      @conversation = policy_scope(Conversation).find(params[:conversation_id])
    end

    def set_post
      @post = ConversationPost.visible_to(current_user)
                              .where(conversation_id: @conversation.id, kind: 'message').find(params[:post_id])
    end
  end
end
