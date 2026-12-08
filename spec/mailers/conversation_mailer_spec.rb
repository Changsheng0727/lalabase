# frozen_string_literal: true

require 'rails_helper'

# What:  ConversationMailer#left_alone, the mail to somebody left alone in
#        conversations of one organisation, as Conversations::AloneSweepJob hands
#        it the conversations (values, no record).
# Why:   the subject stands in the e-mail log and in every mailbox preview: it
#        says that and how often, never which conversation. The body names each
#        conversation as the list names it, who left, and how many of the
#        person's messages nobody else read, a number and never a name.
# How:   rendered in both languages while the sender runs in the other one, and
#        delivered once to read the row of the e-mail log.
RSpec.describe ConversationMailer, :ci_guard, type: :mailer do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin', language_preference: 'de') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:cara) { create(:user, first_name: 'Cara', last_name: 'Chefin') }
  let(:conversation_id) { SecureRandom.uuid }
  let(:scope) { 'conversation_mailer.left_alone' }

  def entry(**values)
    { 'id' => conversation_id, 'title' => 'Angebot Sommerfest', 'people_ids' => [cara.id], 'departed_id' => ben.id,
      'unread' => 2 }.merge(values.transform_keys(&:to_s))
  end

  def mail_to(user, *conversations) = described_class.with(user: user, organisation: organisation, conversations: conversations).left_alone

  def html(mail) = Nokogiri::HTML(mail.html_part.body.to_s)
  def words(mail) = [html(mail).text, mail.text_part.body.to_s].join("\n")

  { 'de' => :en, 'en' => :de }.each do |language, around|
    it "writes in #{language}, the language of the recipient, while the sender runs in #{around}" do
      ada.update!(language_preference: language)

      mail = I18n.with_locale(around) { mail_to(ada, entry) }

      expect(mail.subject).to eq(I18n.t("#{scope}.subject", count: 1, locale: language))
      text = words(mail)
      expect(text).to include(I18n.t("#{scope}.intro", count: 1, organisation: 'Nord GmbH', locale: language))
      expect(text).to include(I18n.t('views.organisations.conversations.show.system_entries.membership_ended',
                                     name: 'Ben Leser', locale: language))
      expect(text).to include(I18n.t("#{scope}.unread", count: 2, locale: language))
      expect(text).to include(I18n.t("#{scope}.add_someone", locale: language))
      expect(text).to include(I18n.t("#{scope}.footer.footer_reason", locale: language))
      expect(text).not_to include(I18n.t("#{scope}.add_someone", locale: around))
    end
  end

  describe 'the subject' do
    it 'says one conversation, or how many, and never a title' do
      one = mail_to(ada, entry)
      two = mail_to(ada, entry, entry('id' => SecureRandom.uuid, 'title' => 'Zweites Thema'))

      expect(one.subject).to eq('Du bist in einer Unterhaltung allein')
      expect(two.subject).to eq('In 2 Unterhaltungen bist du allein')
      [one, two].each do |mail|
        expect(mail.subject).not_to include('Angebot')
        expect(mail.subject).not_to include('Nord GmbH')
      end
      expect(words(two)).to include('Angebot Sommerfest', 'Zweites Thema')
    end
  end

  describe 'the body' do
    it 'names the conversation by its title and nobody who reads or not: a number only' do
      text = words(mail_to(ada, entry))

      expect(text).to include('Angebot Sommerfest')
      expect(text).not_to include('Cara')
      expect(html(mail_to(ada, entry)).at_css('[data-left-alone-unread]').text.strip)
        .to eq('2 deiner Nachrichten dort hat niemand gelesen.')
    end

    it 'leaves the count out where nothing is unread' do
      mail = mail_to(ada, entry('unread' => 0))

      expect(html(mail).at_css('[data-left-alone-unread]')).to be_nil
      expect(words(mail)).not_to include('niemand gelesen')
    end

    it 'names an untitled conversation by the others, as the list does' do
      text = words(mail_to(ada, entry('title' => nil)))

      expect(text).to include('Cara Chefin')
    end

    it 'spells the names as the recipient reads names' do
      ada.update!(preferences: { 'name_display' => 'initial_last' })

      text = words(mail_to(ada, entry('title' => nil)))

      expect(text).to include(I18n.t('views.organisations.conversations.show.system_entries.membership_ended',
                                     name: ben.display_name(mode: 'initial_last')))
      expect(text).to include(cara.display_name(mode: 'initial_last'))
      expect(text).not_to include('Ben Leser', 'Cara Chefin')
    end

    it 'says that nobody reads where nobody left, or where the one who left is erased' do
      nobody = I18n.t('views.organisations.conversations.alone.nobody')
      expect(words(mail_to(ada, entry('departed_id' => nil)))).to include(nobody)

      User.where(id: ben.id).update_all(deleted_at: Time.current)
      text = words(mail_to(ada, entry))
      expect(text).to include(nobody)
      expect(text).not_to include('Ben')
    end

    it 'links to the conversation in the list of its organisation, and lets the person say "never"' do
      mail = mail_to(ada, entry)

      link = html(mail).at_css('a.action-button')['href']
      expect(link).to include("/org/#{organisation.id}/conversations")
      expect(link).to include(conversation_id)
      token = html(mail).css('a').map { |each| each['href'] }.find { |href| href.include?('unsubscribe') }
      payload = JWT.decode(Rack::Utils.parse_query(URI(token).query)['token'], Rails.application.secret_key_base, true,
                           algorithm: 'HS256').first
      expect(payload).to include('user_id' => ada.id, 'organisation_id' => organisation.id,
                                 'event_type' => Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED)
    end
  end

  describe 'the e-mail log' do
    it 'keeps the mailer, the recipient, the neutral subject and the organisation, and no title' do
      ActsAsTenant.with_tenant(organisation) { mail_to(ada, entry).deliver_now }

      row = ActsAsTenant.without_tenant { EmailLog.order(:created_at).last }
      expect(row).to have_attributes(source: 'ConversationMailer#left_alone', recipient_email: ada.email,
                                     subject: 'Du bist in einer Unterhaltung allein', organisation_id: organisation.id)
      expect(row.attributes.values.map(&:to_s).join(' ')).not_to include('Angebot')
    end
  end
end
