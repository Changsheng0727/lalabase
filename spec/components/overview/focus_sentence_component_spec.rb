# frozen_string_literal: true

require 'rails_helper'

# The sentence above the rows of the overview (F53, plan of the overview 5.1): which parts it
# says, in which words, in both languages, and which it leaves out. The numbers are handed in
# through doubles of the briefing and its Overview::Today; that they are the widget's own
# numbers is held by the request spec of the widget "Heute".
RSpec.describe Overview::FocusSentenceComponent, type: :component do
  let(:user) { build_stubbed(:user) }
  let(:organisation) { build_stubbed(:organisation) }
  let(:overdue) { 0 }
  let(:unread) { 0 }
  let(:open_tickets) { 0 }
  let(:hours) { 0.0 }
  let(:time_area) { true }

  let(:today) do
    instance_double(Overview::Today, overdue_count: overdue, unread_count: unread, assigned_open_count: open_tickets)
  end
  let(:briefing) do
    instance_double(Dashboard::DailyBriefing, user: user, organisation: organisation, today: today,
                                              period_hours: { tracked: hours }).tap do |double|
      # Read in the language of the render, like the real one.
      allow(double).to receive(:greeting_phrase) { I18n.t('dashboard.briefing.greeting.evening') }
    end
  end

  before do
    allow(Current).to receive(:area_access_anywhere?).and_call_original
    allow(Current).to receive(:area_access_anywhere?).with(user, organisation, :time_sessions, :read).and_return(time_area)
  end

  def sentence(locale = :de)
    I18n.with_locale(locale) { render_inline(described_class.new(briefing: briefing)) }
    page.find('p[data-overview-sentence]')
  end

  describe 'in German' do
    context 'with one of each' do
      let(:overdue) { 1 }
      let(:unread) { 1 }
      let(:hours) { 1.0 }

      it 'says all three parts, joined as a German list' do
        expect(sentence.text).to eq('Guten Abend. 1 Ticket überfällig, 1 ungelesen an dich und 1,0 h diese Woche.')
      end
    end

    context 'with many of each' do
      let(:overdue) { 2 }
      let(:unread) { 3 }
      let(:hours) { 11.0 }

      it 'says the plural of each' do
        expect(sentence.text).to eq('Guten Abend. 2 Tickets überfällig, 3 ungelesen an dich und 11,0 h diese Woche.')
      end

      it 'puts the overdue tickets, and only them, in red, the word included' do
        red = sentence.all('.text-red-700')

        expect(red.map(&:text)).to eq(['2 Tickets überfällig'])
      end
    end

    context 'with nothing that presses' do
      it 'says so, and that no ticket is open' do
        expect(sentence.text).to eq('Guten Abend. Nichts drängt. Keine offenen Tickets bei dir.')
      end

      it 'counts one open ticket' do
        allow(today).to receive(:assigned_open_count).and_return(1)

        expect(sentence.text).to eq('Guten Abend. Nichts drängt. 1 offenes Ticket bei dir.')
      end

      it 'counts many open tickets, and draws nothing in red' do
        allow(today).to receive(:assigned_open_count).and_return(4)

        expect(sentence.text).to eq('Guten Abend. Nichts drängt. 4 offene Tickets bei dir.')
        expect(sentence).to have_no_css('.text-red-700')
      end
    end
  end

  describe 'in English' do
    let(:overdue) { 2 }
    let(:unread) { 1 }
    let(:hours) { 11.5 }

    it 'says the same in English words and numbers' do
      expect(sentence(:en).text).to eq('Good evening. 2 tickets overdue, 1 unread for you, and 11.5 h this week.')
    end

    it 'says that nothing presses' do
      allow(today).to receive_messages(overdue_count: 0, unread_count: 0, assigned_open_count: 1)
      allow(briefing).to receive(:period_hours).and_return(tracked: 0.0)

      expect(sentence(:en).text).to eq('Good evening. Nothing is pressing. 1 open ticket assigned to you.')
    end
  end

  describe 'a part leaves when its number is zero or its area is missing' do
    let(:overdue) { 2 }
    let(:unread) { 3 }
    let(:hours) { 11.0 }

    it 'leaves out the overdue tickets at zero' do
      allow(today).to receive(:overdue_count).and_return(0)

      expect(sentence.text).to eq('Guten Abend. 3 ungelesen an dich und 11,0 h diese Woche.')
    end

    it 'leaves out the unread rows at zero' do
      allow(today).to receive(:unread_count).and_return(0)

      expect(sentence.text).to eq('Guten Abend. 2 Tickets überfällig und 11,0 h diese Woche.')
    end

    it 'leaves out the hours at zero' do
      allow(briefing).to receive(:period_hours).and_return(tracked: 0.0)

      expect(sentence.text).to eq('Guten Abend. 2 Tickets überfällig und 3 ungelesen an dich.')
    end

    context 'without the time area' do
      let(:time_area) { false }

      it 'leaves out the hours, even booked ones, and does not read them' do
        expect(sentence.text).to eq('Guten Abend. 2 Tickets überfällig und 3 ungelesen an dich.')
        expect(briefing).not_to have_received(:period_hours)
      end
    end

    it 'reads the hours of this week' do
      sentence

      expect(briefing).to have_received(:period_hours).with('this_week')
    end
  end
end
