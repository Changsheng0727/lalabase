# frozen_string_literal: true

require 'rails_helper'

# What: every refusal of the filters of the token inbox
#       (Notifications::InboxQuery#refusal) has its text in German and English,
#       with the same values to fill in.
# Why:  the key is built from a symbol at run time, which i18n-tasks does not
#       see; a missing text would answer "translation missing" in a 400.
RSpec.describe 'locale keys of the inbox query refusals' do
  keys = %w[organisation_entry organisation_conflict unknown_kind not_a_list entry_not_text too_many
            search_not_text search_not_utf8 search_nul search_too_long]

  it 'names every key the inbox query raises' do
    source = Rails.root.join('app/services/notifications/inbox_query.rb').read
    expect(source.scan(/refusal\(:(\w+)/).flatten.uniq).to match_array(keys)
  end

  keys.each do |key|
    it "has #{key} in German and English with the same placeholders" do
      texts = %i[de en].map { |locale| I18n.t("services.notifications.inbox_query.#{key}", locale: locale, default: nil) }
      expect(texts).to all(be_a(String))
      expect(texts.map { |text| text.scan(/%\{\w+\}/).sort }.uniq.size).to eq(1)
    end
  end
end
