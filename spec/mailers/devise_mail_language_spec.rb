# frozen_string_literal: true

require 'rails_helper'

# Three Devise mails typed their whole body in English (email_changed, password_change,
# unlock_instructions), so a German reader got a German subject over an English letter.
RSpec.describe Devise::Mailer, 'the language of the body', type: :mailer do
  let(:user) { create(:user, email: 'person@example.com') }

  english = /\b(Hello|We're|contacting|changed|locked|Click|Unlock)\b/
  german = /\b(Hallo|wurde|gesperrt|entsperren|geändert)\b/

  def mails
    {
      'email_changed' => described_class.email_changed(user),
      'password_change' => described_class.password_change(user),
      'unlock_instructions' => described_class.unlock_instructions(user, 'token-123')
    }
  end

  { de: [german, english], en: [english, german] }.each do |locale, (own, other)|
    it "writes every body in #{locale}" do
      I18n.with_locale(locale) do
        mails.each do |name, mail|
          text = Nokogiri::HTML(mail.body.to_s).text.squish
          expect(text).to match(own), "#{name} in #{locale}: #{text}"
          expect(text).not_to match(other), "#{name} in #{locale}: #{text}"
          expect(text).not_to include('translation missing')
        end
      end
    end
  end

  it 'keeps the unlock link working' do
    html = Nokogiri::HTML(I18n.with_locale(:de) { described_class.unlock_instructions(user, 'token-123').body.to_s })

    expect(html.css('a').map { |a| a['href'] }).to include(a_string_including('unlock_token=token-123'))
  end
end
