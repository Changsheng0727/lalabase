# frozen_string_literal: true

require 'rails_helper'

# What: the setting "E-Mail bei neuen Nachrichten" on the page of the notification settings:
#   three answers in one row ("Nie", "Nur wenn ich gerade nicht in Lalabase bin", "Immer"), the
#   second chosen until the person chooses, stored once for every organisation of the person
#   (User::NotificationSettings#conversation_mail), and no row of NotificationPreference.
# Why: Conversations::MailJob reads this answer before every mail. A value the form did not
#   offer must not reach it, and the question must not stand where the person has no
#   conversations at all.
# How: request specs through the page and its form, the answer read back from the model.
RSpec.describe 'The setting for mails about new messages', type: :request do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:scope) { 'views.organisations.notifications.preferences.conversations' }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [organisation, other_organisation].each do |org|
      ActsAsTenant.with_tenant(org) do
        create(:membership, user: user, organisation: org, role: create(:admin_role, organisation: org))
      end
    end
    sign_in user
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def choices
    Nokogiri::HTML(response.body).css('[data-testid="conversation-mail-choices"] input[type=radio]')
  end

  def chosen = choices.select { |input| input['checked'] }.map { |input| input['value'] }

  def save(value)
    patch preferences_organisation_notifications_path(organisation), params: { conversation_notifications: { mail: value } }
  end

  context 'with conversations on', :conversations_on do
    it 'asks the question with three answers, the second chosen until the person chooses' do
      get preferences_organisation_notifications_path(organisation)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("#{scope}.mail_question"),
                                       I18n.t("#{scope}.explanation", first_wait: '5 Minuten', away_wait: 'eine Stunde'))
      expect(choices.map { |input| input['value'] }).to eq(%w[never when_away always])
      expect(choices.map { |input| input['name'] }.uniq).to eq(['conversation_notifications[mail]'])
      expect(chosen).to eq(['when_away'])
    end

    it 'keeps the answer for every organisation of the person, and stores no preference row' do
      expect { save('always') }.not_to change(NotificationPreference, :count)

      expect(user.reload.notification_settings.conversation_mail).to eq('always')
      get preferences_organisation_notifications_path(other_organisation)
      expect(chosen).to eq(['always'])

      save('never')
      expect(user.reload.notification_settings.conversation_mail).to eq('never')
    end

    # The line under one's own message reads AWAY_WAIT; the page must not promise another wait.
    it 'names the waits the mail job keeps' do
      stub_const('Conversations::MailJob::FIRST_WAIT', 2.minutes)
      stub_const('Conversations::MailJob::AWAY_WAIT', 90.minutes)

      get preferences_organisation_notifications_path(organisation)

      expect(response.body).to include(I18n.t("#{scope}.explanation", first_wait: '2 Minuten', away_wait: '90 Minuten'))
    end

    # The form sends its section with every save, the chosen answer included.
    it 'stores nothing when the answer did not change, so the default stays a default and a stop stays' do
      patch preferences_organisation_notifications_path(organisation),
            params: { ticket_notifications: { on_comment: '1' }, conversation_notifications: { mail: 'when_away' } }

      expect(user.reload.preferences).not_to have_key(User::NotificationSettings::CONVERSATION_PREF_KEY)
      expect(flash[:notice]).not_to include(I18n.t('flash.notifications.conversation_settings_saved'))

      NotificationPreference.create!(user: user, organisation_id: nil, scope_type: nil, scope_id: nil,
                                     event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                                     channel: 'email', enabled: false, frequency: 'never')
      save('never')

      expect(NotificationPreference.where(user: user)).to exist
      expect(user.reload.preferences).not_to have_key(User::NotificationSettings::CONVERSATION_PREF_KEY)
    end

    it 'keeps the answer it had when the stop cannot be taken away' do
      save('always')
      NotificationPreference.create!(user: user, organisation_id: nil, scope_type: nil, scope_id: nil,
                                     event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                                     channel: 'email', enabled: false, frequency: 'never')
      allow_any_instance_of(User::NotificationSettings)
        .to receive(:lift_conversation_mail_stop!).and_raise(ActiveRecord::StatementInvalid)

      expect { save('when_away') }.to raise_error(ActiveRecord::StatementInvalid)

      expect(user.reload.preferences.dig(User::NotificationSettings::CONVERSATION_PREF_KEY, 'mail')).to eq('always')
      expect(NotificationPreference.where(user: user)).to exist
    end

    it 'ignores an answer the form does not offer' do
      save('always')
      save('sometimes')
      save(%w[never])
      patch preferences_organisation_notifications_path(organisation), params: { conversation_notifications: 'never' }
      expect(response).to have_http_status(:redirect)

      expect(user.reload.notification_settings.conversation_mail).to eq('always')
    end

    it 'shows "never" while the mail machinery stopped these mails, until the person chooses again' do
      save('always')
      # What EmailLog writes after a hard bounce, a complaint or a provider unsubscribe.
      NotificationPreference.create!(user: user, organisation_id: nil, scope_type: nil, scope_id: nil,
                                     event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                                     channel: 'email', enabled: false, frequency: 'never')

      get preferences_organisation_notifications_path(organisation)
      expect(chosen).to eq(['never'])

      save('when_away')
      get preferences_organisation_notifications_path(organisation)
      expect(chosen).to eq(['when_away'])
      expect(NotificationPreference.where(user: user)).to be_empty
    end
  end

  it 'does not ask where the person has conversations in no organisation' do
    get preferences_organisation_notifications_path(organisation)

    expect(response).to have_http_status(:ok)
    expect(choices).to be_empty
    expect(response.body).not_to include(I18n.t("#{scope}.mail_question"))
  end
end
