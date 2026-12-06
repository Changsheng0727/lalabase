# frozen_string_literal: true

require 'rails_helper'

# What:  MediaLimits::RefusalNote keeps a measured refusal at the blob and reads it back
#        under the ceilings of the moment.
# Type:  Model spec. Needs libvips.
# Why:   Without the note every request for a variant of a refused image fetched the file
#        from storage again, only to refuse it again. With it the note is all a second
#        request reads. The note holds numbers and no verdict, so it can never outlive
#        its reason: a raised ceiling, a new rule number or a lost note each end it
#        without anybody clearing anything.
RSpec.describe MediaLimits::RefusalNote do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:eight_by_eight) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png') }
  let(:blob) do
    ActiveStorage::Blob.create_and_upload!(io: eight_by_eight.open, filename: 'private name.png',
                                           content_type: 'image/png')
  end
  let(:just_under) { (8 * 8) - 1 }
  let(:measured) { { 'width' => 8, 'height' => 8, 'bands' => 3, 'bytes_per_sample' => 1 } }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def refuse(blob, transformations = { resize_to_limit: [4, 4] })
    blob.variant(transformations).processed
  rescue MediaLimits::Refused => e
    e
  end

  def note(blob)
    blob.reload.metadata[described_class::KEY]
  end

  # The events and log lines of new refusals while the block runs.
  def announced
    events = []
    lines = []
    subscriber = ActiveSupport::Notifications.subscribe(described_class::EVENT) { |event| events << event.payload }
    allow(Rails.logger).to receive(:warn).and_wrap_original do |original, *args, &block|
      lines << args.first.to_s if args.first.to_s.start_with?('[MediaLimits]')
      original.call(*args, &block)
    end
    yield
    [events, lines]
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'a refusal that was measured' do
    before { stub_const('MediaLimits::MAX_PIXELS', just_under) }

    it 'is noted with the rule, the reason and the numbers' do
      refuse(blob)

      expect(note(blob)).to eq(measured.merge('rule' => described_class::RULE, 'reason' => 'too_many_pixels'))
    end

    it 'keeps what an analysis stored beside it' do
      blob.update_columns(metadata: blob.metadata.merge('width' => 8, 'height' => 8, 'analyzed' => true))

      refuse(ActiveStorage::Blob.find(blob.id))

      expect(blob.reload.metadata).to include('width' => 8, 'height' => 8, 'analyzed' => true)
      expect(blob.metadata).to include(described_class::KEY)
    end

    it 'keeps what was written to the row after this request loaded the blob' do
      stale = ActiveStorage::Blob.find(blob.id)
      ActiveStorage::Blob.find(blob.id).update_columns(metadata: blob.metadata.merge('width' => 8, 'analyzed' => true))

      refuse(stale)

      expect(blob.reload.metadata).to include('width' => 8, 'analyzed' => true, described_class::KEY => be_present)
    end

    it 'runs no callback of the blob: no service call, no touch of the record the file hangs on' do
      user = create(:user)
      user.avatar.attach(io: eight_by_eight.open, filename: 'avatar.png', content_type: 'image/png')
      stamp = user.reload.updated_at
      expect(user.avatar.blob.service).not_to receive(:update_metadata)

      travel_to(1.hour.from_now) { refuse(user.avatar.blob) }

      expect(note(user.avatar.blob)).to be_present
      expect(user.reload.updated_at).to eq(stamp)
    end

    it 'is announced once, with numbers and without the file name' do
      events, lines = announced do
        refuse(blob)
        refuse(ActiveStorage::Blob.find(blob.id))
        refuse(ActiveStorage::Blob.find(blob.id), resize_to_limit: [2, 2])
      end

      expect(events).to contain_exactly(
        include(reason: 'too_many_pixels', width: 8, height: 8, bands: 3, bytes_per_sample: 1, max_pixels: just_under,
                blob_id: blob.id, blob_key: blob.key, content_type: 'image/png', byte_size: blob.byte_size)
      )
      expect(lines.size).to eq(1)
      expect(lines.first).to include('reason=too_many_pixels', 'width=8', 'height=8', "max_pixels=#{just_under}",
                                     "blob_id=#{blob.id}")
      expect(lines.first + events.first.to_s).not_to include('private name')
    end

    it 'is announced once when two requests refuse the same picture at the same moment' do
      first = ActiveStorage::Blob.find(blob.id)
      second = ActiveStorage::Blob.find(blob.id)

      events, = announced do
        refuse(first)
        # The second request loaded the blob before the note was there.
        expect(described_class.standing(second)).to be_nil
        refuse(second)
      end

      expect(events.size).to eq(1)
    end
  end

  describe 'a note that stands' do
    before do
      stub_const('MediaLimits::MAX_PIXELS', just_under)
      refuse(blob)
      blob.reload
    end

    it 'refuses the next request without opening the file' do
      expect(blob.service).not_to receive(:download)
      expect(blob.service).not_to receive(:open)

      expect(refuse(blob)).to have_attributes(reason: 'too_many_pixels', measurement: have_attributes(width: 8, height: 8))
    end

    it 'refuses every other size of the picture as well' do
      expect(blob.service).not_to receive(:open)

      expect(refuse(blob, resize_to_fill: [2, 2])).to be_a(MediaLimits::Refused)
    end

    it 'ends when the ceiling takes the picture' do
      stub_const('MediaLimits::MAX_PIXELS', 8 * 8)

      expect(described_class.standing(blob)).to be_nil
      expect(blob.variant(resize_to_limit: [4, 4]).processed).to be_a(ActiveStorage::VariantWithRecord)
    end

    it 'ends when the rule number changes' do
      stub_const('MediaLimits::RefusalNote::RULE', described_class::RULE + 1)

      expect(described_class.standing(blob)).to be_nil
    end

    it 'costs one more measurement when it is lost' do
      blob.update_columns(metadata: blob.metadata.except(described_class::KEY))

      expect(refuse(blob.reload)).to be_a(MediaLimits::Refused)
      expect(note(blob)).to be_present
    end
  end

  describe 'a note of the decoded size' do
    it 'ends when that ceiling takes the picture' do
      stub_const('MediaLimits::MAX_DECODED_BYTES', (8 * 8 * 3) - 1)
      expect(refuse(blob)).to have_attributes(reason: 'too_many_bytes')
      expect(described_class.standing(blob.reload)).to have_attributes(reason: 'too_many_bytes')

      stub_const('MediaLimits::MAX_DECODED_BYTES', 8 * 8 * 3)

      expect(described_class.standing(blob)).to be_nil
    end
  end

  describe 'a note somebody else wrote' do
    def with_note(value)
      blob.update_columns(metadata: blob.metadata.merge(described_class::KEY => value))
      blob.reload
    end

    it 'refuses when its numbers are over a ceiling: a client can refuse its own upload' do
      forged = measured.merge('rule' => described_class::RULE, 'reason' => 'anything', 'width' => 100_000, 'height' => 100_000)

      expect(described_class.standing(with_note(forged))).to have_attributes(reason: 'too_many_pixels')
    end

    it 'never admits: under the ceilings it is nothing, and the gate measures the bytes' do
      stub_const('MediaLimits::MAX_PIXELS', just_under)
      forged = measured.merge('rule' => described_class::RULE, 'reason' => 'too_many_pixels', 'width' => 1, 'height' => 1)

      expect(described_class.standing(with_note(forged))).to be_nil
      expect(refuse(blob)).to have_attributes(reason: 'too_many_pixels', measurement: have_attributes(width: 8))
    end

    it 'counts as none in any shape that is not a measurement' do
      shapes = ['yes', 1, [], [measured], {}, { 'rule' => described_class::RULE }, measured,
                measured.merge('rule' => described_class::RULE.to_s, 'width' => 100_000, 'height' => 100_000),
                measured.merge('rule' => described_class::RULE, 'width' => '100000', 'height' => 100_000),
                measured.merge('rule' => described_class::RULE, 'width' => { 'a' => 1 })]

      # The loop is this example's: one blob read per shape it tries.
      Prosopite.pause do
        shapes.each { |value| expect(described_class.standing(with_note(value))).to be_nil, value.inspect }
      end
    end
  end

  describe 'a file nothing could measure' do
    let(:garbage) do
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new('not a picture at all'), filename: 'picture.png',
                                             content_type: 'image/png', identify: false)
    end

    it 'is refused, announced each time and never noted' do
      # Two requests for one file, each with its own reads: the repetition is the point.
      events, lines = Prosopite.pause { announced { 2.times { refuse(ActiveStorage::Blob.find(garbage.id)) } } }

      expect(events).to all(include(reason: 'unreadable', blob_id: garbage.id))
      expect(events.size).to eq(2)
      expect(lines.size).to eq(2)
      expect(note(garbage)).to be_nil
    end
  end

  describe 'a note that cannot be written' do
    it 'leaves the refusal what it is and reports the failure' do
      stub_const('MediaLimits::MAX_PIXELS', just_under)
      allow(ActiveStorage::Blob).to receive(:lock).and_raise(ActiveRecord::LockWaitTimeout)
      expect(Rails.error).to receive(:report).with(instance_of(ActiveRecord::LockWaitTimeout), hash_including(handled: true))

      expect(refuse(blob)).to have_attributes(reason: 'too_many_pixels')
      expect(note(blob)).to be_nil
    end
  end
end
