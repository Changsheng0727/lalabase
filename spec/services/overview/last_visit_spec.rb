# frozen_string_literal: true

require 'rails_helper'

# From when the overview widget "Seit dem letzten Besuch" counts (Overview::LastVisit): the two
# stamps of a person in an organisation, through a working day, over a night, on a first visit and
# after a long absence, and what the write leaves alone.
RSpec.describe Overview::LastVisit do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:monday_morning) { Time.zone.local(2026, 11, 30, 9, 0) }
  let(:fallback) { Time.zone.local(2026, 11, 30, 6, 0) }

  # A visit at `now`, as the page makes it: note it, then ask from when the widget counts. A fresh
  # user is loaded each time, as a request does.
  def visit(now, in_organisation: organisation, fallback_at: fallback)
    visit = described_class.new(user: User.find(user.id), organisation: in_organisation, fallback: fallback_at, now: now)
    visit.record!
    visit.since
  end

  def stamps(of: organisation)
    User.find(user.id).preference_store.overview_visit(of)
  end

  describe 'a first visit' do
    it 'counts from the fallback and notes when the page was opened' do
      expect(visit(monday_morning)).to eq(fallback)
      expect(stamps).to eq('last_view' => monday_morning.iso8601)
    end
  end

  describe 'through a working day' do
    it 'keeps counting from the same moment, however often the page is opened' do
      visit(monday_morning)

      expect(visit(monday_morning + 20.minutes)).to eq(fallback)
      expect(visit(monday_morning + 3.hours)).to eq(fallback)
      expect(visit(monday_morning + 7.hours)).to eq(fallback)
      expect(stamps).to eq('last_view' => (monday_morning + 7.hours).iso8601)
    end

    it 'writes at most every fifteen minutes' do
      visit(monday_morning)

      expect { visit(monday_morning + 14.minutes) }.not_to(change { stamps })
      expect { visit(monday_morning + 16.minutes) }.to change { stamps['last_view'] }.to((monday_morning + 16.minutes).iso8601)
    end
  end

  describe 'the next morning' do
    it 'counts from the last look of the day before' do
      visit(monday_morning)
      last_look = monday_morning + 8.hours
      visit(last_look)

      tuesday = monday_morning + 1.day
      expect(visit(tuesday, fallback_at: fallback + 1.day)).to eq(last_look)
      expect(stamps).to eq('shown_since' => last_look.iso8601, 'last_view' => tuesday.iso8601)
    end

    it 'keeps that moment through the day that follows' do
      visit(monday_morning)
      tuesday = monday_morning + 1.day
      visit(tuesday)

      expect(visit(tuesday + 5.hours)).to eq(monday_morning)
      expect(visit(tuesday + 7.hours)).to eq(monday_morning)
    end

    it 'takes exactly eight hours away for away, and a minute less for the same day' do
      visit(monday_morning)
      expect(visit(monday_morning + 8.hours - 1.minute)).to eq(fallback)
      # The look before this one was 7:59 after the first: eight hours from THAT one count.
      expect(visit(monday_morning + 16.hours - 1.minute)).to eq(monday_morning + 8.hours - 1.minute)
    end
  end

  describe 'after a long absence' do
    it 'never looks further back than fourteen days' do
      visit(monday_morning)
      back = monday_morning + 30.days

      expect(visit(back)).to eq(back - 14.days)
      # The stamp itself keeps the real moment; only the reading is capped.
      expect(stamps['shown_since']).to eq(monday_morning.iso8601)
    end

    it 'caps a fallback that old as well' do
      expect(visit(monday_morning, fallback_at: monday_morning - 20.days)).to eq(monday_morning - 14.days)
    end
  end

  describe 'a reading without a visit (the preview of the editor)' do
    it 'notes nothing' do
      reading = described_class.new(user: user, organisation: organisation, fallback: fallback, now: monday_morning)

      expect { reading.since }.not_to(change { User.find(user.id).preferences })
    end
  end

  describe 'the stamps of another organisation' do
    it 'are its own' do
      visit(monday_morning)
      visit(monday_morning + 1.day, in_organisation: other_organisation)

      expect(stamps).to eq('last_view' => monday_morning.iso8601)
      expect(stamps(of: other_organisation)).to eq('last_view' => (monday_morning + 1.day).iso8601)
      # The first organisation was not looked at since Monday: Wednesday counts from there.
      expect(visit(monday_morning + 2.days)).to eq(monday_morning)
    end
  end

  describe 'a stamp that cannot be trusted' do
    def store(values)
      user.update_columns(preferences: user.preferences.merge('overview_visits' => { organisation.id => values }))
    end

    it 'counts as none when it is no time' do
      store('shown_since' => 'gestern', 'last_view' => 42)

      expect(visit(monday_morning)).to eq(fallback)
      expect(stamps).to eq('last_view' => monday_morning.iso8601)
    end

    it 'counts as none when it lies in the future' do
      store('shown_since' => (monday_morning + 1.day).iso8601, 'last_view' => (monday_morning + 2.days).iso8601)

      expect(visit(monday_morning)).to eq(fallback)
    end

    it 'reads nothing from a slot that holds no stamps' do
      user.update_columns(preferences: user.preferences.merge('overview_visits' => 'kaputt'))

      expect(visit(monday_morning)).to eq(fallback)
    end

    it 'writes stamps that can be read again over a slot that held none' do
      user.update_columns(preferences: user.preferences.merge('overview_visits' => 'kaputt'))
      visit(monday_morning)

      expect(stamps).to eq('last_view' => monday_morning.iso8601)
      expect(User.find(user.id).preferences['overview_visits']).to eq(organisation.id => { 'last_view' => monday_morning.iso8601 })
    end
  end

  describe 'the write' do
    # The visit is noted on a GET, by itself. Written back as the whole column, it would undo a
    # setting the person changed in another tab after this request loaded them.
    it 'leaves a preference alone that changed after the user was loaded' do
      loaded = User.find(user.id)
      User.find(user.id).preference_store.set('name_display', 'initial_last')

      described_class.new(user: loaded, organisation: organisation, fallback: fallback, now: monday_morning).record!

      stored = User.find(user.id).preferences
      expect(stored['name_display']).to eq('initial_last')
      expect(stored.dig('overview_visits', organisation.id, 'last_view')).to eq(monday_morning.iso8601)
    end

    it 'keeps the other preferences and the stamps of other organisations' do
      user.preference_store.set('items_per_page', 50)
      visit(monday_morning, in_organisation: other_organisation)
      visit(monday_morning)

      stored = User.find(user.id).preferences
      expect(stored['items_per_page']).to eq(50)
      expect(stored['overview_visits'].keys).to contain_exactly(organisation.id, other_organisation.id)
    end

    it 'touches neither updated_at nor a callback of the user' do
      expect { visit(monday_morning) }.not_to(change { User.find(user.id).updated_at })
    end

    it 'hands the loaded user the stamps it wrote, without leaving it changed' do
      loaded = User.find(user.id)
      visit = described_class.new(user: loaded, organisation: organisation, fallback: fallback, now: monday_morning)
      visit.record!

      expect(loaded.preference_store.overview_visit(organisation)).to eq('last_view' => monday_morning.iso8601)
      expect(loaded).not_to be_changed
    end

    it 'leaves a change of the loaded user that is not saved yet to that save' do
      loaded = User.find(user.id)
      loaded.preferences = loaded.preferences.merge('name_display' => 'initial_last')

      described_class.new(user: loaded, organisation: organisation, fallback: fallback, now: monday_morning).record!

      expect(loaded.preferences_changed?).to be(true)
      expect(loaded.preferences['name_display']).to eq('initial_last')
      expect(stamps).to eq('last_view' => monday_morning.iso8601)
    end
  end
end
