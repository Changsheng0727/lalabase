# frozen_string_literal: true

require 'rails_helper'

# What: Api::V1::PersonRef, how /api/v1 names a person with an account (API 1.27.0).
# Why: one shape for every person of REST, the picture only where it is asked for (REST,
#   never the MCP tools), an address that stays the same within a slot and a version that
#   stays the same across slots: a client keeps pictures by version and asks again only for
#   a new one.
RSpec.describe Api::V1::PersonRef do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, first_name: 'Pia', last_name: 'Probe') }
  let(:url_options) { { host: 'lalabase.example.com', protocol: 'https' } }

  def with_url_options(&) = ActiveStorage::Current.set(url_options: url_options, &)

  describe '.names_only' do
    it 'names id and name, and no picture, also of a person who has one' do
      give_picture(user)

      expect(described_class.names_only.call(user)).to eq(id: user.id, name: 'Pia Probe')
      expect(described_class.names_only).not_to be_pictures
    end

    it 'keeps the id of an account that is gone' do
      expect(described_class.names_only.call(nil, id: 'gone')).to eq(id: 'gone', name: nil)
    end
  end

  describe '.with_pictures' do
    it 'names the picture of a person who has one' do
      give_picture(user)

      ref = with_url_options { described_class.with_pictures.call(user) }

      expect(ref.keys).to eq(%i[id name picture])
      expect(ref[:picture][:url]).to start_with('https://lalabase.example.com/rails/active_storage/representations/proxy/')
      expect(ref[:picture][:version]).to match(/\A\h{24}\z/)
    end

    it 'names null for a person without a picture and for an account that is gone' do
      ref = described_class.with_pictures

      expect(ref.call(user)).to eq(id: user.id, name: 'Pia Probe', picture: nil)
      expect(ref.call(nil, id: 'gone')).to eq(id: 'gone', name: nil, picture: nil)
    end

    it 'names null for a picture that is not stored yet (a form whose save failed)' do
      unsaved = User.new(first_name: 'Neu', last_name: 'Person')
      unsaved.avatar.attach(io: Rails.root.join(ApiPersonPictures::PICTURE_FILE).open, filename: 'avatar.png',
                            content_type: 'image/png')

      expect(unsaved.avatar).to be_attached
      expect(described_class.with_pictures.picture(unsaved)).to be_nil
    end

    it 'refuses to build an address without the url options of a request' do
      give_picture(user)

      ActiveStorage::Current.set(url_options: nil) do
        expect { described_class.with_pictures.call(user) }.to raise_error(ArgumentError, /url_options/)
      end
    end
  end

  describe 'address and version' do
    let(:slot) { ActiveStorage.urls_expire_in.to_i }
    let(:start) { Time.at(Time.current.to_i - (Time.current.to_i % slot) + slot).utc }

    before { give_picture(user) }

    def picture_at(moment) = with_url_options { described_class.with_pictures(now: moment).picture(user) }

    it 'gives one address within a slot and another in the next, with one version' do
      first = picture_at(start + 1.second)
      late = picture_at(start + slot - 1.second)
      following = picture_at(start + slot + 1.second)

      expect(late[:url]).to eq(first[:url])
      expect(following[:url]).not_to eq(first[:url])
      expect([first, late, following].pluck(:version).uniq.size).to eq(1)
    end

    it 'signs the address until the end of the next slot' do
      expect(UserAvatar.picture_expires_at(start + 1.second)).to eq(start + (2 * slot))
    end

    it 'gives a new picture a new version, and the same file the same one' do
      before = picture_at(start)[:version]
      other = create(:user)
      give_picture(other)

      user.avatar.attach(io: Rails.root.join('spec/fixtures/files/avatar_quadrants.png').open, filename: 'avatar.png',
                         content_type: 'image/png')
      user.save!

      expect(picture_at(start)[:version]).not_to eq(before)
      expect(with_url_options { described_class.with_pictures(now: start).picture(other) }[:version]).to eq(before)
    end

    it 'never names the storage key' do
      picture = picture_at(start)

      expect(picture.values.join).not_to include(user.avatar.blob.key)
    end
  end

  describe '#including and #preload' do
    it 'includes the picture only with pictures' do
      expect(described_class.with_pictures.including(:user)).to eq(user: { avatar_attachment: :blob })
      expect(described_class.names_only.including(:user)).to eq(:user)
    end

    it 'loads the pictures of accounts already read, and nothing without pictures' do
      give_picture(user)
      plain = User.find(user.id)
      described_class.names_only.preload([plain])
      expect(plain.association(:avatar_attachment)).not_to be_loaded

      described_class.with_pictures.preload([plain, nil, plain])
      expect(plain.association(:avatar_attachment)).to be_loaded
    end

    # One account read by two queries (the people of a conversation and the author of its
    # last message, a creator who is also an assignee) is two records that compare equal.
    it 'loads the picture of every copy of an account, not only of the first' do
      give_picture(user)
      first = User.find(user.id)
      second = User.find(user.id)

      described_class.with_pictures.preload([first, second])

      expect([first, second].map { |copy| copy.association(:avatar_attachment).loaded? }).to eq([true, true])
      expect(second.avatar_attachment.association(:blob)).to be_loaded
    end
  end
end
