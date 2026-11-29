# frozen_string_literal: true

# A notification row about a conversation, built the way the writer of such
# rows builds it: the conversation is the subject, the recipient and the author
# take part in it as active members of its organisation (only then is the row
# the recipient's to read, Notification.readable), the row has no project, and
# the payload names posts and people by id only. The examples that use it show
# that a surface draws such a row without the conversation's title and without
# a link to the conversation.
module ConversationNotificationRows
  CONVERSATION_TITLE = 'Budget Nord GmbH'

  # Returns [row, conversation].
  def conversation_notification_row(organisation:, recipient:, author:, title: CONVERSATION_TITLE, at: Time.current)
    ActsAsTenant.with_tenant(organisation) do
      conversation = create(:conversation, organisation: organisation, creator: author, title: title)
      # Setup, not code under test: one membership lookup per person.
      Prosopite.pause { [author, recipient].uniq.each { |person| take_part_in(conversation, person) } }
      post = create(:conversation_post, conversation: conversation, organisation: organisation, user: author)
      row = Notification.create!(
        organisation: organisation, recipient: recipient, actor: author, notifiable: conversation,
        project: nil, event_type: 'conversation_posted', channel: 'in_app', priority: 'normal', score: 30,
        group_count: 1, first_event_at: at, happened_at: at, last_event_at: at,
        payload: { 'first_post_id' => post.id, 'last_post_id' => post.id, 'post_ids' => [post.id],
                   'actor_ids' => [author.id] },
        group_key: "conversation:#{conversation.id}", dedupe_fingerprint: SecureRandom.hex(16)
      )
      [row, conversation]
    end
  end

  # The participant row of an active member. A person the example made no
  # member of the organisation becomes one, as the writer of a conversation
  # would refuse them otherwise.
  def take_part_in(conversation, person)
    organisation = conversation.organisation
    unless Membership.active.exists?(user_id: person.id, organisation_id: organisation.id)
      membership = Membership.find_by(user_id: person.id, organisation_id: organisation.id)
      membership ? membership.update!(active: true) : create(:membership, user: person, organisation: organisation, active: true)
    end
    create(:conversation_participant, conversation: conversation, organisation: organisation, user: person)
  end

  # The output names neither the conversation's title nor the conversation:
  # no address with its id and no address of a conversation page.
  def expect_no_trace_of_conversation(html, conversation)
    expect(html).not_to include(conversation.title)
    expect(html).not_to include(conversation.id)
    expect(html).not_to include('/conversations')
  end
end

RSpec.configure do |config|
  config.include ConversationNotificationRows
end
