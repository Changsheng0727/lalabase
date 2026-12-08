# frozen_string_literal: true

# The times of a page of the conversations in the reader's own zone
# (User#time_zone): the clock of a post, the line of its day, the moment in its
# title, the line under one's own new message (organisations/conversations/
# _after_send) and the times of the list. The mail about new messages
# (NotificationMailer#conversation_posts) names the same posts in the
# recipient's zone, so the page and the mail say one time.
#
# Every answer that draws posts of a conversation runs in it (the page, a
# reply, a page of older or newer posts, the list above the organisations and
# its lane): the line of a day is compared as the server wrote it
# (conversation_days_controller.js), and two answers in two zones would split a
# day in two. So does the answer that draws the line of a waiting invitation
# again (Organisations::ConversationInvitationsController#resend): the page
# names the end of the period in this zone, and the answer names it again.
#
# Only these pages: the rest of the application still shows its times in the
# zone of the application (UTC).
module ReaderTimeZone
  extend ActiveSupport::Concern

  included do
    around_action :in_reader_time_zone
  end

  private

  def in_reader_time_zone(&)
    zone = current_user&.time_zone
    zone ? Time.use_zone(zone, &) : yield
  end
end
