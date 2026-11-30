# frozen_string_literal: true

# What the pages of the conversations say about a conversation.
module ConversationsHelper
  # How long the newest post has to stand on screen before the page says it
  # showed it (the conversation-read controller, PATCH read with up_to).
  READ_AFTER_MS = 5000

  def conversation_read_after_ms
    READ_AFTER_MS
  end

  # The others in a conversation, in the reader's spelling of names. Everybody
  # with a participant row: a conversation loaded with its people
  # (Conversation.with_people) costs no query here.
  def conversation_other_people(conversation)
    conversation.people.reject { |person| person.id == current_user.id }
  end

  def conversation_people_names(conversation)
    conversation_other_people(conversation).map { |person| viewer_display_name(person) }.to_sentence
  end

  # What a conversation is called for its reader: its title, else the others
  # who take part.
  def conversation_name(conversation)
    conversation.title.presence || conversation_people_names(conversation).presence ||
      t('views.organisations.conversations.shared.untitled')
  end

  # The stamp of what a page shows: of the newest post it drew, or of none
  # (Conversations::LiveSignal.stamp). The live signal carries the same kind of
  # stamp for the newest post of the conversation.
  def conversation_live_stamp(conversation, newest)
    Conversations::LiveSignal.stamp(conversation_id: conversation.id, position: newest&.position.to_i)
  end

  # Whether Enter sends: on a desk it does (Shift+Enter is a new line), on a
  # phone Enter is a new line and the button sends.
  def conversation_enter_sends?(viewport_mode)
    viewport_mode != 'mobile'
  end
end
