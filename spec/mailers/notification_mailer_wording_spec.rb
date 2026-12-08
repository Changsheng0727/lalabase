# frozen_string_literal: true

require 'rails_helper'

# What:  what a notification mail says about itself, in German and in English: no subject
#        calls it a "Benachrichtigung", the foot of the layout gives its reason and its links
#        in the language the mail is drawn in, and the links name the settings for
#        "Mitteilungen" ("notification settings"). The link that ends a kind of mail says
#        that it ends the mails: the rows in the list keep coming.
# Why:   the foot was two English sentences typed into the layout, so a mail closed in English
#        whatever language it was drawn in, and one subject had a word of its own
#        ("Benachrichtigung") for what the page calls "Mitteilungen".
# How:   the mails are read from the class, so a new one is asked the same questions and
#        needs a row here. Seven of the thirteen ask a record for a reader it does not have
#        (`absent` below) and raise before they draw a line. That is a defect of those mails,
#        not of their words: the records of this spec answer the missing readers themselves,
#        so that every mail can be read, and one example tells when a reader is back.
#        The text parts end with the shared foot (notification_mailer/_text_footer), the mail
#        about many tickets and the two index mails with lines of their own; the words of both
#        parts are read for the other language (`foreign_words`).
RSpec.describe NotificationMailer, 'the words of a notification mail', type: :mailer do
  # The event a row of each mail carries. A mail that is new to the class has no entry here
  # and fails until it gets one. Two mails have no event of their own: any row draws them.
  event_of = {
    'ticket_comment' => 'ticket_commented', 'ticket_assignment' => 'ticket_assigned',
    'ticket_status_changed' => 'ticket_status_changed', 'ticket_blocker' => 'ticket_blocker',
    'ticket_priority_changed' => 'ticket_status_changed', 'document_added' => 'document_added',
    'mention' => 'mention', 'project_announcement' => 'project_announcement',
    'system_message' => 'system_message', 'tickets_bulk_changed' => 'tickets_bulk_changed',
    'index_completed' => 'index_completed', 'index_failed' => 'index_failed',
    'generic_notification' => 'ticket_unassigned', 'conversation_posts' => 'conversation_posted'
  }.freeze

  # A mail that names its own reason and its own way to end it (@footer_scope of the mailer),
  # and the word that link ends it by: the mail about new messages is about "Nachrichten", the
  # place of the conversations, and its link switches off one setting, not the mails of an event.
  footer_of = Hash.new('notification_mailer.layout').merge(
    'conversation_posts' => 'notification_mailer.conversation_posts.footer'
  ).freeze
  ending_word = Hash.new(nil).merge('conversation_posts' => { de: 'Nachrichten', en: 'messages' }).freeze

  # A record's class and the reader a mail asks it for in vain.
  absent = [[Notification, :action_url], [Notification, :notifiable_display_name], [Document, :name]].freeze

  # The words the mails and the page had for the list before, and the ones a mail may not
  # say about itself in English.
  old_words = { de: /Inbox|Benachrichtig|Konversation|Meldung/i, en: /inbox/i }.freeze
  new_word = { de: 'Mitteilungen', en: 'notification' }.freeze

  # Words of the other language that only the templates themselves could have typed (the
  # records of this spec carry German data, so the English list names no German article).
  # Until 2026-12-07 every mail but the bulk and index ones typed its body in English.
  foreign_words = {
    de: /\b(View|Project|Priority|Description|Previous|commented|assigned|changed|marked|added|mentioned|announcement|performed|sent|Manage|Unsubscribe|This (?:email|notification))\b/,
    en: /\b(hat|öffnen|Projekt|Priorität|Beschreibung|Kommentar|Mitteilungen|Einstellungen|geändert|erwähnt)\b/
  }.freeze

  # How the link that ends a kind of mail names what it ends. The door behind it switches off
  # the mail channel of one event and nothing else.
  by_mail = { de: 'per Mail', en: 'mails' }.freeze

  let(:organisation) { create(:organisation, name: 'Werkbank GmbH') }
  let(:project) { create(:project, organisation: organisation) }
  let(:recipient) { create(:user) }
  let(:ticket) { create(:ticket, project: project, organisation: organisation) }
  let(:document) { create(:document, project: project, organisation: organisation) }
  let(:repository) do
    create(:project_repository, project: project, organisation: organisation, full_name: 'acme/backend',
                                connected_by_user: recipient)
  end

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause # these examples read words, not queries
  end

  after { ActsAsTenant.current_tenant = nil }

  # A record that answers a reader it lacks. One that has the reader keeps its own.
  def answering(record, reader, answer)
    record.define_singleton_method(reader) { answer } unless record.respond_to?(reader)
    record
  end

  def subject_and_payload_of(action)
    case action
    when 'project_announcement' then [project, { 'announcement_content' => 'Am Montag bleibt das Lager zu.' }]
    when 'tickets_bulk_changed'
      [project, { 'parameters' => { 'count' => 3, 'ticket_numbers' => [101, 102], 'changes' => 'Status' } }]
    when 'index_completed', 'index_failed' then [repository, { 'full_name' => 'acme/backend' }]
    when 'document_added' then [answering(document, :name, 'Lieferschein'), {}]
    when 'system_message' then [ticket, { 'message' => 'Heute Nacht wird gewartet.' }]
    when 'conversation_posts' then conversation_with_post
    else [ticket, {}]
    end
  end

  # A conversation the recipient takes part in, with one message of somebody else: the mail
  # reads its posts through the rule, as the recipient reads them.
  def conversation_with_post
    author = create(:user, first_name: 'Ada', last_name: 'Autorin')
    [author, recipient].each do |user|
      create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    end
    conversation = create(:conversation, creator: author, title: 'Regal wackelt')
    [author, recipient].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    post = Actors::PostToConversation.call(conversation: conversation, params: { body: 'Das Regal steht schief.' },
                                           current_user: author).resource
    [conversation, { 'post_ids' => [post.id] }]
  end

  # Called inside I18n.with_locale: the recipient reads the language the example draws in,
  # because a mail is written in its recipient's language, not in the one around it.
  def row_of(action, event_type)
    recipient.update!(language_preference: I18n.locale.to_s)
    subject, payload = subject_and_payload_of(action)
    row = create(:notification, recipient: recipient, organisation: organisation, project: project,
                                notifiable: subject, event_type: event_type, channel: 'email', payload: payload)
    answering(answering(row, :action_url, nil), :notifiable_display_name, 'Regal wackelt')
  end

  def link_named(html, name)
    html.css('a').find { |link| link.text.squish == name }.tap do |link|
      expect(link).to be_present, "no link \"#{name}\" among #{html.css('a').map { |a| a.text.squish }.inspect}"
    end
  end

  # What the reader of a mail reads: its subject and both bodies, addresses left out (the
  # address of the page says /inbox, and stays).
  def words_of(mail)
    text = mail.text_part.body.to_s.gsub(%r{https?://\S+}, '')
    [mail.subject, Nokogiri::HTML(mail.html_part.body.to_s).text, text].join("\n")
  end

  it 'has a row for every mail of the class' do
    expect(described_class.action_methods.sort).to eq(event_of.keys.sort)
    expect(Notification.event_types.keys).to include(*event_of.values)
  end

  # Red here means a mail got its reader back: take it out of `absent`, and once the list is
  # empty the records of this spec answer nothing themselves any more.
  it 'answers for a record only the readers the record really lacks' do
    absent.each do |klass, reader|
      expect(klass.method_defined?(reader)).to be(false), "#{klass}##{reader} is back: drop it from the list"
    end
  end

  described_class.action_methods.sort.each do |action|
    %i[de en].each do |locale|
      other = (%i[de en] - [locale]).first

      it "draws #{action} in #{locale} with its own words about itself" do
        I18n.with_locale(locale) do
          mail = described_class.public_send(action, row_of(action, event_of.fetch(action)))
          html = Nokogiri::HTML(mail.html_part.body.to_s)
          foot = html.at_css('.footer').text.squish

          expect(mail.subject).to be_present
          footer = footer_of[action]
          expect(foot).to include(I18n.t("#{footer}.footer_reason", locale: locale))
          expect(foot).not_to include(I18n.t("#{footer}.footer_reason", locale: other))

          settings = link_named(html, I18n.t('notification_mailer.layout.footer_settings', locale: locale))
          all_settings = link_named(html, I18n.t('notification_mailer.layout.all_settings', locale: locale))
          unsubscribe = link_named(html, I18n.t("#{footer}.unsubscribe_type", locale: locale))
          [settings, all_settings].each { |link| expect(link.text).to include(new_word.fetch(locale)) }
          expect(unsubscribe.text).to include(ending_word[action]&.fetch(locale) || new_word.fetch(locale))
          expect(settings['href']).to end_with(preferences_organisation_notifications_path(organisation))
          expect(all_settings['href']).to eq(settings['href'])
          expect(unsubscribe['href']).to include('unsubscribe')
          expect(unsubscribe.text).to include(by_mail.fetch(locale))

          expect(mail.subject).not_to match(old_words.fetch(locale))
          expect(words_of(mail)).not_to match(old_words.fetch(locale))
          expect(words_of(mail)).not_to match(foreign_words.fetch(locale))
          expect(mail.body.encoded).not_to include('translation missing')
        end
      end
    end
  end

  # The mail about many tickets has a text part with lines of its own for the two links, one
  # set for each of its three events. They name the links as the foot of the HTML part does:
  # it is the same mail, the same door and the same page.
  describe 'the text part of the mail about many tickets' do
    %w[tickets_bulk_changed tickets_bulk_moved tickets_bulk_deleted].each do |event|
      %i[de en].each do |locale|
        it "names both links of #{event} in #{locale} as the foot of the layout does" do
          text = I18n.with_locale(locale) do
            described_class.tickets_bulk_changed(row_of('tickets_bulk_changed', event)).text_part.body.to_s
          end
          ending, settings = %w[unsubscribe preferences].map do |name|
            text.lines.find { |line| line.match?(%r{: https?://\S+#{name}}) }.to_s.split(': http').first
          end

          expect(ending).to eq(I18n.t('notification_mailer.layout.unsubscribe_type', locale: locale))
          expect(ending).to include(new_word.fetch(locale)).and include(by_mail.fetch(locale))
          expect(settings.downcase).to eq(I18n.t('notification_mailer.layout.footer_settings', locale: locale).downcase)
          expect(settings).to include(new_word.fetch(locale).capitalize)
        end
      end
    end
  end

  # A mail always has its organisation, so its tab title is the organisation's name. The
  # layout's own word stands where one is missing; it is drawn here without a mailer.
  describe 'the title of the layout without an organisation' do
    def layout_alone
      Nokogiri::HTML(ActionController::Base.render(
                       inline: '<p>Regal wackelt</p>', layout: 'layouts/notification_mailer',
                       assigns: { preferences_url: 'https://example.com/settings',
                                  unsubscribe_url: 'https://example.com/unsubscribe' }
                     ))
    end

    { de: 'Mitteilung', en: 'Notification' }.each do |locale, word|
      it "is \"#{word}\" in #{locale}" do
        html = I18n.with_locale(locale) { layout_alone }

        expect(html.text).to include('Regal wackelt')
        expect(html.at_css('title').text).to eq(word)
        expect(html.at_css('.footer').text).to include(I18n.t('notification_mailer.layout.footer_reason', locale: locale))
        expect(html.text).not_to match(old_words.fetch(locale))
      end
    end
  end
end
