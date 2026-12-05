# frozen_string_literal: true

require 'rails_helper'

# What:  what the live broadcast of a new or changed inbox row puts on the
#        stream of its recipient's navigation: the two unread numbers
#        (notifications, and messages: one per conversation with something
#        unread), and nothing else.
# Why:   the stream reaches every open page of the recipient in that
#        organisation. It carried one number, in which a row about a
#        conversation counted as a notification. It carries two now, both from
#        Notifications::UnreadSplit, as plain integers (the broadcast is
#        rendered later, in a job), and still nothing of what was written: no
#        title, no text, no id of a conversation.
# How:   the whole payload is read: the arguments of every job the broadcast
#        enqueues, and what each job sends once it runs.
RSpec.describe 'The unread counts of a live broadcast', :ci_guard do
  let(:on) { create(:organisation, :conversations_enabled, name: 'Nord GmbH') }
  let(:off) { create(:organisation, name: 'Süd GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user, first_name: 'Ada', last_name: 'Autorin') }

  after { ActsAsTenant.current_tenant = nil }

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  # Four unread rows about tickets and two unread conversations, one with three
  # posts in its one row: the two numbers differ from each other and from their sum.
  def mix_in(org)
    Prosopite.pause do
      project = in_org(org) do
        create(:membership, user: reader, organisation: org, role: create(:admin_role, organisation: org), active: true)
        create(:project, organisation: org)
      end
      { tickets: unread_ticket_rows(recipient: reader, project: project, count: 4),
        conversations: unread_conversation_rows(organisation: org, recipient: reader, author: author, posts: [1, 3]) }
    end
  end

  # What the block puts on the wire: the arguments of every job it enqueues,
  # and what each job hands to the cable when it runs.
  def on_the_wire
    sent = []
    allow(ActionCable.server).to receive(:broadcast) { |stream, content| sent << [stream, content.to_s] }
    jobs = nil
    with_test_queue_adapter do
      yield
      jobs = enqueued_jobs.map { |job| { job: job[:job], args: ActiveJob::Arguments.deserialize(job[:args]) } }
      # Every job loads the tenant it was enqueued with. Two jobs run in a row
      # here are two workers' reads, not a loop of the service.
      Prosopite.pause { drain_enqueued_jobs }
    end
    { jobs: jobs, sent: sent, text: [jobs.map { |job| job[:args].to_json }, sent.map(&:last)].join("\n") }
  end

  def announce(row, org, **)
    on_the_wire { in_org(org) { Notifications::BroadcastService.new(row, **).broadcast_creation } }
  end

  # The one job that renders the count streams, as [stream, rendering].
  def count_job(wire)
    jobs = wire[:jobs].select { |job| job[:job] == Turbo::Streams::BroadcastJob }
    expect(jobs.size).to eq(1)
    jobs.first[:args]
  end

  # The numbers in the markup the count job sent: each of the three frames, in
  # the stream of the recipient's navigation in that organisation.
  def sent_counts(wire, org)
    contents = wire[:sent].select { |stream, _content| stream == Notifications::Streams.badge(reader, org) }.map(&:last)
    streams = Nokogiri::HTML5.fragment(contents.grep(/nav_notifications_count/).sole).css('turbo-stream')
    expect(streams.map { |stream| [stream['action'], stream['target']] })
      .to eq([%w[replace nav_notifications_count], %w[replace nav_messages_count], %w[replace notification_count_data]])
    bell, chat, data = streams.map { |stream| Nokogiri::HTML5.fragment(stream.at_css('template').inner_html).element_children.sole }
    { bell: [bell['data-notification-count-listener-count-value'], bell.at_css('[data-unread-marker="count"]').text.strip],
      chat: [chat['data-notification-count-listener-count-value'], chat.at_css('[data-unread-marker="count"]').text.strip],
      data: [data['data-notification-count-data-count-value'], data['data-notification-count-data-messages-value']] }
  end

  # The reads are this spec's own, once per conversation it looks for.
  def expect_nothing_of(conversation, wire)
    post, words = Prosopite.pause do
      found = in_org(conversation.organisation) { ConversationPost.where(conversation_id: conversation.id).sole }
      [found, found.content.to_plain_text]
    end
    aggregate_failures do
      expect(words).to be_present
      expect(wire[:text]).not_to include(conversation.title)
      expect(wire[:text]).not_to include(conversation.id)
      expect(wire[:text]).not_to include(post.id)
      expect(wire[:text]).not_to include(words)
      expect(wire[:text]).not_to include('/conversations')
      expect(wire[:text]).not_to include(author.id)
      expect(wire[:text]).not_to include(author.last_name)
    end
  end

  describe 'where conversations are switched on' do
    let!(:mix) { mix_in(on) }

    it 'sends both numbers for a new row about a conversation, and nothing of the conversation' do
      row, conversation = mix[:conversations].last

      wire = announce(row, on)
      stream, rendering = count_job(wire)

      expect(stream).to eq(Notifications::Streams.badge(reader, on))
      expect(rendering).to eq(partial: 'notifications/unread_count_streams', locals: { unread_count: 4, messages_count: 2 })
      expect(rendering[:locals].values).to all(be_an(Integer))
      expect(sent_counts(wire, on)).to eq(bell: %w[4 4], chat: %w[2 2], data: %w[4 2])
      expect(wire[:text]).not_to include(row.id)
      mix[:conversations].map(&:last).each { |each_conversation| expect_nothing_of(each_conversation, wire) }
      expect(conversation.title).to be_present
    end

    it 'sends the same two numbers for a row about a ticket' do
      row = mix[:tickets].first

      wire = announce(row, on)
      _stream, rendering = count_job(wire)

      expect(rendering[:locals]).to eq(unread_count: 4, messages_count: 2)
      expect(sent_counts(wire, on)).to eq(bell: %w[4 4], chat: %w[2 2], data: %w[4 2])
      expect(wire[:text]).not_to include(row.notifiable.title)
      mix[:conversations].map(&:last).each { |conversation| expect_nothing_of(conversation, wire) }
    end

    it 'sends them after an update as well' do
      row = mix[:tickets].first
      in_org(on) { row.mark_as_read! }

      wire = on_the_wire { in_org(on) { Notifications::BroadcastService.new(row).broadcast_update } }

      expect(count_job(wire).last[:locals]).to eq(unread_count: 3, messages_count: 2)
    end

    it 'takes the numbers a caller counted before and counts nothing itself' do
      counted = in_org(on) { Notifications::UnreadSplit.call(user: reader, organisation: on) }
      expect(Notifications::UnreadSplit).not_to receive(:call)

      wire = announce(mix[:tickets].first, on, precomputed_unread: counted)

      expect(count_job(wire).last[:locals]).to eq(unread_count: 4, messages_count: 2)
    end

    # The job renders in the language its enqueuer ran in. The words of the two
    # frames are the recipient's all the same, whoever wrote.
    it 'writes the words of the frames in the language of the recipient' do
      reader.update!(language_preference: 'en')
      row, = mix[:conversations].first

      wire = I18n.with_locale(:de) { announce(row, on) }

      contents = wire[:sent].map(&:last).grep(/nav_messages_count/).sole
      expect(contents).to include(I18n.t('navigation.messages_label', count: 2, locale: :en))
      expect(contents).to include('Messages, 2 conversations with unread messages')
      expect(contents).not_to include(I18n.t('navigation.messages_label', count: 2, locale: :de))
      expect(contents).not_to include('Mitteilungen')
    end
  end

  describe 'where conversations are switched off' do
    it 'sends everything as notifications and no message' do
      mix = mix_in(off)
      row, conversation = mix[:conversations].first

      wire = announce(row, off)

      expect(count_job(wire).last[:locals]).to eq(unread_count: 6, messages_count: 0)
      expect(sent_counts(wire, off)).to eq(bell: %w[6 6], chat: %w[0 0], data: %w[6 0])
      expect_nothing_of(conversation, wire)
    end
  end

  # "Neue Mitteilungen" above the list of an organisation's inbox says that the
  # list has a row it does not show yet. A row about a conversation is no row
  # of that list where conversations have a place of their own, so it raises
  # no banner there. The two numbers are sent all the same.
  describe 'the banner above the list of the notifications' do
    def banners(wire, org)
      wire[:sent].select { |stream, _content| stream == Notifications::Streams.notifications(reader, org) }
                 .map(&:last).grep(/#{Notifications::BroadcastService::BANNER_ID}/o)
    end

    it 'is not sent for a row about a conversation where conversations are on, and both numbers are' do
      mix = mix_in(on)
      row, = mix[:conversations].last

      wire = announce(row, on)

      aggregate_failures do
        expect(banners(wire, on)).to be_empty
        expect(wire[:sent].map(&:first)).to eq([Notifications::Streams.badge(reader, on)])
        expect(count_job(wire).last[:locals]).to eq(unread_count: 4, messages_count: 2)
        expect(sent_counts(wire, on)).to eq(bell: %w[4 4], chat: %w[2 2], data: %w[4 2])
      end
    end

    it 'is sent for a row about a ticket where conversations are on' do
      mix = mix_in(on)

      wire = announce(mix[:tickets].first, on)

      aggregate_failures do
        expect(banners(wire, on).size).to eq(1)
        expect(banners(wire, on).sole).to include(I18n.t('views.organisations.notifications.new_banner.text'))
        expect(count_job(wire).last[:locals]).to eq(unread_count: 4, messages_count: 2)
      end
    end

    it 'is sent for a row about a conversation where conversations are off' do
      mix = mix_in(off)
      row, = mix[:conversations].last

      wire = announce(row, off)

      aggregate_failures do
        expect(banners(wire, off).size).to eq(1)
        expect(count_job(wire).last[:locals]).to eq(unread_count: 6, messages_count: 0)
      end
    end

    # Which rows those are is one owner's answer (the guard of the conversations
    # holds that this file names none of their models).
    it 'asks the one owner of the rows listed elsewhere' do
      mix = mix_in(on)
      row, = mix[:conversations].last
      expect(Inbox::ListedElsewhere).to receive(:row?).with(row).and_call_original

      announce(row, on)
    end
  end

  # The delivery of an event counts once per recipient and hands the numbers on.
  describe 'the numbers the fanout counts ahead (Notifications::FanoutService#batch_broadcast)' do
    it 'are the two numbers of each recipient' do
      mix = mix_in(on)
      row = mix[:tickets].first
      handed = []
      allow(Notifications::BroadcastService).to receive(:new) do |notification, **options|
        handed << [notification.id, options]
        instance_double(Notifications::BroadcastService, broadcast_creation: nil)
      end

      in_org(on) { Notifications::FanoutService.allocate.send(:batch_broadcast, [row]) }

      expect(handed.map(&:first)).to eq([row.id])
      expect(handed.first.last.keys).to eq([:precomputed_unread])
      expect(handed.first.last[:precomputed_unread]).to have_attributes(notifications: 4, messages: 2)
    end
  end
end
