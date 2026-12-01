# frozen_string_literal: true

# What the pages of the conversations say about a conversation.
module ConversationsHelper
  # How long the newest post has to stand on screen before the page says it
  # showed it (the conversation-read controller, PATCH read with up_to).
  READ_AFTER_MS = 5000

  def conversation_read_after_ms
    READ_AFTER_MS
  end

  # Every opening owns its replies and timeline pages. A late answer must not
  # touch another conversation, or a fresh draft after reopening the same one.
  # This is presentation identity only; the controllers still ask the read rule.
  def conversation_view_token
    @conversation_view_token ||= begin
      token = params[:conversation_view]
      if %w[create timeline].include?(action_name) && token.is_a?(String) && token.match?(/\A[0-9a-f]{32}\z/)
        token
      else
        SecureRandom.hex(16)
      end
    end
  end

  def conversation_stream_target(conversation, id)
    "[data-conversation-id='#{conversation.id}'][data-conversation-view='#{conversation_view_token}'] ##{id}"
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

  # The stamp of a conversation whose newest post stands at `position`, 0 for
  # none (Conversations::LiveSignal.stamp). Every post on a page carries the
  # stamp of its own position, so the newest post on the page is the stamp of
  # what the page shows, whichever answer drew it; the live signal carries the
  # stamp of the newest post of the conversation.
  def conversation_live_stamp(conversation_id, position)
    Conversations::LiveSignal.stamp(conversation_id: conversation_id, position: position.to_i)
  end

  # Where a page of a conversation listens for its live signal: the channel
  # that asks the read rule before it streams (Conversations::LiveChannel). The
  # page names the conversation and carries no signed stream name: one signed
  # by Turbo would open the stream without the rule, for good, to whoever
  # copied it.
  def conversation_live_source(conversation)
    tag.turbo_cable_stream_source(channel: Conversations::LiveChannel.name, data: { conversation_id: conversation.id })
  end

  # Whether Enter sends: on a desk it does (Shift+Enter is a new line), on a
  # phone Enter is a new line and the button sends.
  def conversation_enter_sends?(viewport_mode)
    viewport_mode != 'mobile'
  end
end
