# frozen_string_literal: true

require 'rails_helper'

# What:  the sentence a row falls back to when its own message cannot be worded
#        (NotificationPresenter#message), in German and in English.
# Why:   the sentence was typed into the presenter in German and opened with
#        "Benachrichtigung:", so the cockpit, a mail and the token inbox answered an English
#        reader in German, under a word the page no longer uses. It comes from the locale
#        files now (notifications.fallback_message) and opens with no word for the list.
# How:   a comment row whose message raises, as it does for a payload that lacks a value.
RSpec.describe NotificationPresenter, 'the sentence a row falls back to', :ci_guard do
  let(:organisation) { create(:organisation) }
  let(:project) { create(:project, organisation: organisation) }
  let(:actor) { create(:user, first_name: 'Nina', last_name: 'Beispiel') }
  let(:ticket) { create(:ticket, project: project, organisation: organisation, title: 'Regal wackelt') }
  let(:row) do
    create(:notification, recipient: create(:user), organisation: organisation, project: project, notifiable: ticket,
                          actor: actor, event_type: 'ticket_commented', channel: 'in_app', payload: {})
  end

  before do
    ActsAsTenant.current_tenant = organisation
    row
    allow(I18n).to receive(:t).and_call_original
    allow(I18n).to receive(:t).with('notifications.messages.ticket_commented', any_args)
                              .and_raise(I18n::MissingInterpolationArgument.new(:excerpt, {}, 'message'))
    allow(Rails.logger).to receive(:warn)
  end

  after { ActsAsTenant.current_tenant = nil }

  {
    de: 'Nina Beispiel hat eine Aktion zu #%<number>s Regal wackelt durchgeführt',
    en: 'Nina Beispiel performed an action on #%<number>s Regal wackelt'
  }.each do |locale, sentence|
    it "is worded in #{locale}" do
      message = I18n.with_locale(locale) { described_class.new(row).message }

      expect(message).to eq(format(sentence, number: ticket.number))
      expect(message).not_to match(/Benachrichtig|Mitteilung|Notification|Inbox/i)
    end
  end

  it 'has its sentence in both languages, each with the two names it takes' do
    %i[de en].each do |locale|
      expect(I18n.exists?('notifications.fallback_message', locale, fallback: false)).to be(true)
      sentence = I18n.t('notifications.fallback_message', locale: locale, actor: 'A', subject: 'B')
      expect(sentence).to include('A', 'B')
    end
  end
end
