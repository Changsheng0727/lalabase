# frozen_string_literal: true

require 'rails_helper'

# What: writing one message into a conversation. The person must read it, the
#   conversation must be open and have somebody else in it; the text is plain text;
#   the conversation's clock moves to the post, and the author's read mark moves
#   only to an explicitly shown message (seen_up_to); the others get their row.
# Why: a write that skipped a controller's check must still not land, and a post is
#   the one thing that notifies the people of a conversation.
# How the examples are built: every refusal stands next to the same person or the same
#   conversation getting through, and "nothing written" is counted, not assumed.
RSpec.describe Actors::PostToConversation, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member_of(organisation) }
  let(:reader) { member_of(organisation) }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord GmbH') }
  let(:start) { Time.zone.local(2026, 11, 24, 9, 0, 0) }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(org, active: true)
    user = create(:user)
    create(:membership, user: user, organisation: org, role: create(:role, organisation: org), active: active)
    User.find(user.id)
  end

  def post(as: author, body: "Guten Morgen,\n\nhier ist der Stand.", at: start + 1.minute, seen_up_to: nil)
    travel_to(at)
    described_class.call(conversation: Conversation.find(conversation.id), params: { body: body }, current_user: as,
                         seen_up_to: seen_up_to)
  end

  def posts
    conversation.conversation_posts.reload.to_a
  end

  def participant(user)
    conversation.conversation_participants.find_by!(user_id: user.id)
  end

  def rows
    Notification.where(notifiable: conversation).to_a
  end

  it 'writes the message from plain text and answers with the post' do
    result = post(body: "Guten Morgen,\n\n<b>hier</b> ist der Stand.")

    expect(result).to be_success
    expect(posts.size).to eq(1)
    written = posts.first
    expect(result.resource).to eq(written)
    expect(written).to have_attributes(user_id: author.id, kind: 'message', origin: 'web',
                                       organisation_id: organisation.id)
    expect(written.content.body.to_html).to include('<p>Guten Morgen,</p>', '&lt;b&gt;hier&lt;/b&gt;')
  end

  it 'keeps the door it came through' do
    travel_to(start + 1.minute)
    result = described_class.call(conversation: conversation, params: { body: 'Hallo' }, current_user: author,
                                  origin: 'token')

    expect(result).to be_success
    expect(posts.first.origin).to eq('token')
  end

  it "moves the conversation's last_post_at to the post and reads nothing by itself" do
    expect(Conversation.find(conversation.id).last_post_at).to eq(start)
    expect(participant(author).last_read_position).to eq(0)

    result = post(at: start + 5.minutes)

    written_at = result.resource.created_at
    expect(written_at).to eq(start + 5.minutes)
    expect(Conversation.find(conversation.id).last_post_at).to eq(written_at)
    expect(participant(author).last_read_position).to eq(0)
    expect(participant(reader).last_read_position).to eq(0)
  end

  it 'writes the row of the other participant in the same transaction and none for the author' do
    result = post

    expect(result).to be_success
    expect(rows.map(&:recipient_id)).to eq([reader.id])
    expect(rows.first.payload).to eq('first_post_id' => result.resource.id, 'last_post_id' => result.resource.id,
                                     'post_ids' => [result.resource.id],
                                     'actor_ids' => [author.id])
  end

  it 'sends the new row after the commit, and only the creation' do
    sent = []
    allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, row, **options|
      original.call(row, **options).tap do |service|
        allow(service).to receive(:broadcast_creation).and_wrap_original do |broadcast|
          sent << row.recipient_id
          broadcast.call
        end
        allow(service).to receive(:broadcast_update).and_raise('no update expected')
      end
    end

    post

    expect(sent).to eq([reader.id])
  end

  # Telling the others is a hint, sent after the commit. Until 2026-11-30 a
  # broadcast that failed there (the queue database away for a moment) raised
  # into the actor: the written message came back "not sent", its author sent
  # it again and it stood twice, and the live signal behind the broadcasts
  # never ran. Answered here as production answers an unexpected error.
  it 'answers a written message as written when telling the readers fails, and still signals the open pages' do
    allow(Rails.application.config.x.actors).to receive(:reraise_unexpected).and_return(false)
    allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, row, **options|
      original.call(row, **options).tap do |service|
        allow(service).to receive(:broadcast_creation).and_raise(ActiveRecord::ConnectionNotEstablished, 'queue database away')
      end
    end
    allow(Rails.error).to receive(:report)
    allow(Conversations::LiveSignal).to receive(:call)

    result = post

    expect(result).to be_success
    expect(result.resource).to eq(posts.sole)
    expect(rows.map(&:recipient_id)).to eq([reader.id])
    expect(Conversations::LiveSignal).to have_received(:call).with(conversation_id: conversation.id, position: 1,
                                                                   organisation: conversation.organisation)
    expect(Rails.error).to have_received(:report)
      .with(an_instance_of(ActiveRecord::ConnectionNotEstablished), hash_including(handled: true))
  end

  it "reads the author's own row up to the message the caller showed, so the next post starts from there" do
    shown = post(as: reader).resource
    own_row = Notification.find_by!(notifiable: conversation, recipient_id: author.id)
    expect(own_row).to have_attributes(state: 'queued', group_count: 1)

    expect(post(as: author, at: start + 2.minutes, seen_up_to: shown.id)).to be_success

    expect(own_row.reload).to have_attributes(state: 'read', group_count: 1)
    expect(participant(author).last_read_position).to eq(shown.position)
    later = post(as: reader, at: start + 3.minutes).resource
    expect(own_row.reload).to have_attributes(state: 'queued', group_count: 1)
    expect(own_row.payload).to include('first_post_id' => later.id, 'last_post_id' => later.id)
  end

  it 'leaves the messages after the shown one unread when the author replies' do
    shown = post(as: reader).resource
    unseen = post(as: reader, at: start + 2.minutes).resource
    own_row = Notification.find_by!(notifiable: conversation, recipient_id: author.id)
    expect(own_row).to have_attributes(state: 'queued', group_count: 2)

    expect(post(as: author, at: start + 3.minutes, seen_up_to: shown.id)).to be_success

    expect(own_row.reload).to have_attributes(state: 'queued', group_count: 1)
    expect(own_row.payload).to include('first_post_id' => unseen.id, 'last_post_id' => unseen.id)
    expect(participant(author).last_read_position).to eq(shown.position)
  end

  it 'takes the participant rows before the notification rows when a reply reads and brings back' do
    shown = post(as: reader).resource
    post(as: reader, at: start + 2.minutes)
    participant(reader).update!(archived_at: start)
    locks = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      sql = payload[:sql]
      table = sql[/\AUPDATE "(\w+)"/, 1] || (sql[/FROM "(\w+)"/, 1] if sql.include?(' FOR '))
      locks << table if %w[conversation_participants notifications].include?(table)
    end

    expect(post(as: author, at: start + 3.minutes, seen_up_to: shown.id)).to be_success

    ActiveSupport::Notifications.unsubscribe(subscriber)
    expect(locks).to include('conversation_participants', 'notifications')
    expect(locks.rindex('conversation_participants')).to be < locks.index('notifications')
  end

  it 'reads nothing for a reply that names no shown message, from whatever door' do
    post(as: reader)
    own_row = Notification.find_by!(notifiable: conversation, recipient_id: author.id)
    expect(own_row).to have_attributes(state: 'queued', group_count: 1)

    travel_to(start + 2.minutes)
    result = described_class.call(conversation: conversation, params: { body: 'Antwort' }, current_user: author,
                                  origin: 'token')

    expect(result).to be_success
    expect(own_row.reload).to have_attributes(state: 'queued', group_count: 1)
    expect(participant(author).last_read_position).to eq(0)
  end

  it 'refuses a shown message of another conversation and writes nothing' do
    other = create(:conversation, creator: author, title: 'Rechnung Süd')
    [author, reader].each { |user| create(:conversation_participant, conversation: other, user: user) }
    travel_to(start + 1.minute)
    foreign = described_class.call(conversation: other, params: { body: 'Hallo' }, current_user: reader).resource
    expect(foreign).to be_persisted

    result = post(at: start + 2.minutes, seen_up_to: foreign.id)

    expect(result.code).to eq(:invalid_post)
    expect(posts).to be_empty
  end

  it 'reads the conversation as the database holds it under the lock, and a mark set meanwhile refuses nothing' do
    loaded = Conversation.find(conversation.id)
    Conversation.where(id: conversation.id).update_all(frozen_at: start)
    expect(loaded.frozen_at).to be_nil

    travel_to(start + 1.minute)
    result = described_class.call(conversation: loaded, params: { body: 'Hallo' }, current_user: author)

    expect(result).to be_success
    expect(posts.map(&:id)).to eq([result.resource.id])
    expect(loaded.frozen_at).to eq(start)
    expect(Conversation.find(conversation.id).frozen_at).to eq(start)
  end

  it 'sends the new row under the tenant of the conversation, also when the caller set none' do
    loaded = Conversation.find(conversation.id)
    sent = []
    allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, row, **options|
      original.call(row, **options).tap do |service|
        allow(service).to receive(:broadcast_creation).and_wrap_original do |broadcast|
          sent << [row.recipient_id, ActsAsTenant.current_tenant&.id]
          broadcast.call
        end
      end
    end
    ActsAsTenant.current_tenant = nil
    travel_to(start + 1.minute)

    result = described_class.call(conversation: loaded, params: { body: 'Hallo' }, current_user: author)

    expect(result).to be_success
    expect(sent).to eq([[reader.id, organisation.id]])
    ActsAsTenant.current_tenant = organisation
    expect(rows.map(&:recipient_id)).to eq([reader.id])
  end

  it 'refuses a text that is no valid UTF-8 and writes nothing' do
    result = post(body: (+"a\xFFb").force_encoding(Encoding::UTF_8))

    expect(result.code).to eq(:invalid_body)
    expect(result.errors).to eq([I18n.t('services.actors.conversations.invalid_body')])
    expect(posts).to be_empty
  end

  it 'refuses a member who takes no part, and writes nothing' do
    outsider = member_of(organisation)
    expect(post(as: author)).to be_success
    expect(posts.size).to eq(1)

    result = post(as: outsider, at: start + 2.minutes)

    expect(result).not_to be_success
    expect(result.code).to eq(:forbidden)
    expect(result.errors).to eq([I18n.t('services.actors.conversations.forbidden')])
    expect(posts.size).to eq(1)
  end

  it 'refuses a participant whose membership is not active any more' do
    expect(post(as: reader)).to be_success
    Membership.find_by!(user_id: reader.id, organisation_id: organisation.id).update!(active: false)

    result = post(as: User.find(reader.id), at: start + 2.minutes)

    expect(result.code).to eq(:forbidden)
    expect(posts.size).to eq(1)
  end

  it 'writes into a conversation whose mark is set, as without it, and leaves the mark as it stood' do
    expect(post).to be_success
    Conversation.where(id: conversation.id).update_all(frozen_at: start)

    result = post(at: start + 2.minutes)

    expect(result).to be_success
    expect(posts.size).to eq(2)
    expect(Conversation.find(conversation.id).frozen_at).to eq(start)
  end

  # The texts of a closed conversation went with its refusals: no actor raises them,
  # and a text left in one language would stand for nothing.
  it 'has no text for a closed conversation, in either language' do
    keys = %w[services.actors.conversations.frozen services.actors.conversations.closed]

    expect(%i[de en].product(keys).select { |locale, key| I18n.exists?(key, locale) }).to be_empty
  end

  it 'refuses a conversation nobody else reads any more' do
    expect(post).to be_success
    Membership.find_by!(user_id: reader.id, organisation_id: organisation.id).update!(active: false)

    result = post(at: start + 2.minutes)

    expect(result.code).to eq(:alone)
    expect(posts.size).to eq(1)
  end

  { 'only blank lines' => "  \n\n ", 'no text' => nil, 'a list' => %w[Hallo] }.each do |name, body|
    it "refuses a text of #{name} and writes nothing" do
      result = post(body: body)

      expect(result.code).to eq(:blank_body)
      expect(result.errors).to eq([I18n.t('services.actors.conversations.blank_body')])
      expect(posts).to be_empty
    end
  end

  it 'takes a text of one word' do
    expect(post(body: 'Hallo')).to be_success
    expect(posts.size).to eq(1)
  end

  context 'with a real outer transaction', :real_transactions do
    before do
      @broadcasts = []
      allow(Notifications::BroadcastService).to receive(:new).and_wrap_original do |original, row, **options|
        original.call(row, **options).tap do |service|
          allow(service).to receive(:broadcast_creation).and_wrap_original do |broadcast|
            @broadcasts << [row.id, ActsAsTenant.current_tenant&.id]
            broadcast.call
          end
        end
      end
    end

    it 'broadcasts a new row only after the outer commit, under its tenant' do
      row_id = nil
      ActiveRecord::Base.transaction do
        expect(post).to be_success
        row_id = rows.sole.id
        expect(@broadcasts).to be_empty
        ActsAsTenant.current_tenant = nil
      end

      expect(@broadcasts).to eq([[row_id, organisation.id]])
      expect(ActsAsTenant.current_tenant).to be_nil
    end

    it 'broadcasts nothing when the outer transaction rolls back' do
      ActiveRecord::Base.transaction do
        expect(post).to be_success
        expect(@broadcasts).to be_empty
        raise ActiveRecord::Rollback
      end

      expect(@broadcasts).to be_empty
      expect(posts).to be_empty
      expect(rows).to be_empty
    end

    it 'broadcasts a reopened row after commit and sends nothing for a fold' do
      expect(post).to be_success
      row = rows.sole
      row.mark_as_read!
      @broadcasts.clear

      ActiveRecord::Base.transaction do
        expect(post(at: start + 2.minutes)).to be_success
        expect(@broadcasts).to be_empty
      end
      expect(@broadcasts).to eq([[row.id, organisation.id]])
      @broadcasts.clear

      ActiveRecord::Base.transaction do
        expect(post(at: start + 3.minutes)).to be_success
        expect(@broadcasts).to be_empty
      end
      expect(@broadcasts).to be_empty
      expect(row.reload.group_count).to eq(2)
    end
  end
end
