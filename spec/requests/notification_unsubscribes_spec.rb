# frozen_string_literal: true

require 'rails_helper'

# What: the door behind the unsubscribe link at the foot of a notification mail, for somebody
#   without a session. The link shows a page; only its button switches off. For the mail about
#   new messages in a conversation the button sets the one setting of that mail to "never" (for
#   every organisation of the person) and the page says so and leads to the settings; for every
#   other mail it switches off its event by mail in the link's organisation.
# Why: the link carries no session, only a signed token, and a mail scanner opens it before the
#   person does. A GET must change nothing, a token that is forged or ran out must change
#   nothing, and the button must switch off exactly what the mail said it would.
# How: the conversation link is read out of a mail as the mailer draws it; the other tokens
#   are signed the way the mailer signs them.
RSpec.describe 'The unsubscribe link of a notification mail', :ci_guard, :conversations_on, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:author) { member }
  let(:reader) { member }
  let(:page_scope) { 'views.notification_unsubscribes.show' }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def member
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    user
  end

  def token_for(user, event_type, key: Rails.application.secret_key_base, exp: 1.year.from_now)
    JWT.encode({ user_id: user.id, event_type: event_type, organisation_id: organisation.id, exp: exp.to_i },
               key, 'HS256')
  end

  # The address the foot of a real mail about new messages leads to.
  def link_from_mail
    conversation = create(:conversation, creator: author, title: 'Budget')
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    post = Actors::PostToConversation.call(conversation: conversation, params: { body: 'Hallo' },
                                           current_user: author).resource
    row = create(:notification, recipient: reader, organisation: organisation, project: nil, notifiable: conversation,
                                event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                                channel: Notifications::Constants::CHANNEL_EMAIL, payload: { 'post_ids' => [post.id] })
    html = Nokogiri::HTML(NotificationMailer.conversation_posts(row).html_part.decoded)
    text = I18n.t('notification_mailer.conversation_posts.footer.unsubscribe_type', locale: reader.language_preference)
    href = html.css('a').find { |link| link.text.squish == text }&.[]('href')
    expect(href).to be_present
    URI.parse(href).request_uri
  end

  def setting_of(user) = user.reload.notification_settings.conversation_mail

  describe 'the mail about new messages' do
    it 'shows a page on the link and changes nothing; the button sets "never" and the page says so' do
      address = link_from_mail

      get address
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("#{page_scope}.conversation_explanation"))
      expect(response.body).to include(I18n.t("#{page_scope}.unsubscribe"))
      expect(setting_of(reader)).to eq('when_away')

      patch address
      expect(response).to redirect_to(address)
      expect(setting_of(reader)).to eq('never')
      expect(setting_of(author)).to eq('when_away')

      follow_redirect!
      expect(response.body).to include(I18n.t("#{page_scope}.conversation_off"))
      expect(response.body).to include(I18n.t("#{page_scope}.settings_link"))
      expect(response.body).to include(preferences_organisation_notifications_path(organisation))
      expect(response.body).not_to include(I18n.t("#{page_scope}.unsubscribe"))
    end

    # The page has no session, so without the language in the link it took the browser's.
    it 'opens in the language of the mail, whatever the browser asks for, and keeps it after the button' do
      reader.update!(language_preference: 'en')
      address = link_from_mail
      expect(Rack::Utils.parse_query(URI.parse(address).query)['locale']).to eq('en')

      get address, headers: { 'Accept-Language' => 'de' }
      expect(response.body).to include(I18n.t("#{page_scope}.conversation_explanation", locale: :en))
      action = Nokogiri::HTML(response.body).at_css('main form, form[action*="unsubscribe"]')&.[]('action')
      expect(Rack::Utils.parse_query(URI.parse(action).query)['locale']).to eq('en')

      patch action, headers: { 'Accept-Language' => 'de' }
      follow_redirect!(headers: { 'Accept-Language' => 'de' })
      expect(response.body).to include(I18n.t("#{page_scope}.conversation_off", locale: :en))
    end

    it 'writes no row of the notification preferences' do
      address = link_from_mail

      expect { patch address }.not_to change(NotificationPreference, :count)
    end
  end

  describe 'a token that is no good' do
    let(:event) { Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED }

    it 'changes nothing when it is signed with another key' do
      forged = token_for(reader, event, key: 'not-the-secret-key-base')

      get unsubscribe_notifications_path(token: forged)
      expect(response).to have_http_status(:bad_request)
      patch unsubscribe_notifications_path(token: forged)

      expect(response).to have_http_status(:bad_request)
      expect(setting_of(reader)).to eq('when_away')
    end

    it 'changes nothing once it ran out' do
      expired = token_for(reader, event, exp: 1.minute.ago)

      patch unsubscribe_notifications_path(token: expired)

      expect(response).to have_http_status(:bad_request)
      expect(setting_of(reader)).to eq('when_away')
    end
  end

  describe 'the mail of any other event' do
    let(:event) { 'document_added' }

    it 'shows a page on the link, and the button switches that event off by mail in the organisation' do
      address = unsubscribe_notifications_path(token: token_for(reader, event))

      get address
      expect(response).to have_http_status(:ok)
      expect(NotificationPreference.where(user: reader)).to be_empty

      patch address
      preference = NotificationPreference.find_by!(user: reader, organisation: organisation, event_type: event)
      expect(preference).to have_attributes(channel: 'email', enabled: false)
      expect(setting_of(reader)).to eq('when_away')

      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("#{page_scope}.settings_link"))
    end

    # The notice stands above the page's own sentence: both name the event by its
    # title in the page's language, never by its key.
    it 'names the event by its title in the notice after the button' do
      address = unsubscribe_notifications_path(token: token_for(reader, event), locale: 'de')

      patch address
      follow_redirect!

      notice = I18n.t('flash.notification_unsubscribes.unsubscribed', locale: :de,
                                                                      event_type: I18n.t("notifications.titles.#{event}", locale: :de))
      expect(CGI.unescapeHTML(response.body)).to include(notice)
      expect(response.body).not_to include(event.humanize)
    end
  end
end
