# frozen_string_literal: true

# Unread inbox rows of the two kinds an organisation's navigation counts
# apart: rows about tickets (notifications) and rows about conversations
# (messages). For the examples that read the two numbers, so each of them
# builds its mix the same way.
module UnreadMixRows
  # `count` unread in-app rows, each about a ticket of its own in `project`: the
  # rows of one ticket are read together, so a read of one of these rows leaves
  # the others unread.
  def unread_ticket_rows(recipient:, project:, count:)
    organisation = project.organisation
    ActsAsTenant.with_tenant(organisation) do
      Array.new(count) do
        ticket = create(:ticket, project: project, organisation: organisation)
        create(:notification, recipient: recipient, organisation: organisation, project: project,
                              notifiable: ticket, channel: 'in_app', state: 'queued')
      end
    end
  end

  # One unread row per conversation the recipient takes part in, as pairs of
  # row and conversation. Each entry of `posts` is one conversation and says how
  # many posts are folded into its row: three posts are still one row.
  def unread_conversation_rows(organisation:, recipient:, author:, posts: [1])
    posts.each_with_index.map do |folded, index|
      row, conversation = conversation_notification_row(organisation: organisation, recipient: recipient,
                                                        author: author, title: "Budget-Giraffe #{index + 1}")
      row.update_columns(group_count: folded)
      [row, conversation]
    end
  end
end

RSpec.configure do |config|
  config.include UnreadMixRows
end
