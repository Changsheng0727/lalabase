# frozen_string_literal: true

require 'rails_helper'

# What: the mail about new messages in a conversation (NotificationMailer#conversation_posts),
#   in German and in English: the subject is the title, or who wrote; every post of the row in
#   full with its author and time in the recipient's zone; one button into the list of the
#   conversations with this one open; the sentence that a reply reaches nobody, and a Reply-To
#   that makes it true: the noreply address of the instance.
# Why: the mail carries correspondence out of Lalabase. It must name nobody by a login address
#   (the authors' or anybody's but the recipient's, which only stands in To), and a reply must
#   not land in the mailbox of the sender (SMTP_USERNAME, or the organisation's own), where
#   somebody may read it beside the conversation. It must carry the message as written,
#   escaped, never a translation the page keeps at it.
# How: the row is written the way Conversations::MailJob writes it (post ids in the payload),
#   the posts through the actor the page uses, and the mail is read whole, headers included.
RSpec.describe NotificationMailer, '#conversation_posts', :ci_guard, type: :mailer do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member(first: 'Anna', last: 'Autorin', email: 'anna.login@example.com') }
  let(:reader) { member(first: 'Ben', last: 'Leser', email: 'ben.login@example.com') }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord') }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def member(first:, last:, email:)
    user = create(:user, first_name: first, last_name: last, email: email)
    create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    user
  end

  def write(body, at:, as: author)
    travel_to(at) do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                      current_user: as).resource
    end
  end

  def row_for(posts)
    create(:notification, recipient: reader, organisation: organisation, project: nil, notifiable: conversation,
                          event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                          channel: Notifications::Constants::CHANNEL_EMAIL, actor: author,
                          payload: { 'post_ids' => posts.map(&:id) })
  end

  def whole(mail)
    [mail.encoded, mail.html_part.decoded, mail.text_part.decoded].join("\n")
  end

  let(:first) { write("Hier ist der Stand.\n\nZweiter Absatz <b>fett</b>", at: Time.zone.local(2026, 12, 8, 9, 15)) }
  let(:second) { write('Bitte bis Freitag', at: Time.zone.local(2026, 12, 8, 9, 20)) }

  {
    de: { subject: 'Budget Nord', open: 'Unterhaltung öffnen', no_reply: 'erreicht niemanden', clock: '10:15' },
    en: { subject: 'Budget Nord', open: 'Open conversation', no_reply: 'reaches nobody', clock: '10:15' }
  }.each do |locale, words|
    it "is written in the recipient's language, #{locale}, with every post in full" do
      reader.update!(language_preference: locale.to_s, timezone: 'Europe/Berlin')
      mail = described_class.conversation_posts(row_for([first, second]))

      expect(mail.subject).to eq(words[:subject])
      text = mail.text_part.decoded
      html = Nokogiri::HTML(mail.html_part.decoded)
      expect(text).to include('Hier ist der Stand.', 'Zweiter Absatz <b>fett</b>', 'Bitte bis Freitag', 'Anna Autorin')
      expect(html.text).to include('Hier ist der Stand.', 'Bitte bis Freitag', 'Anna Autorin', words[:clock])
      expect(html.css('b')).to be_empty
      expect(html.text).to include('Zweiter Absatz <b>fett</b>')
      expect(text).to include(words[:no_reply])
      expect(html.text).to include(words[:no_reply])

      button = html.css('a.action-button').sole
      expect(button.text.squish).to eq(words[:open])
      expect(button['href']).to end_with("/org/#{organisation.id}/conversations?conversation=#{conversation.id}")
      expect(button['href']).not_to include('#')
      expect(mail.body.encoded).not_to include('translation missing')
    end
  end

  it 'names who wrote when the conversation has no title' do
    conversation.update!(title: nil)
    reader.update!(language_preference: 'de')

    expect(described_class.conversation_posts(row_for([first])).subject).to eq('Neue Nachricht von Anna Autorin')
    expect(described_class.conversation_posts(row_for([first, second])).subject)
      .to eq('Neue Nachrichten von Anna Autorin')
  end

  it 'names an author as the page names them to the recipient' do
    conversation.update!(title: nil)
    reader.update!(language_preference: 'de', preferences: { 'name_display' => 'first_last_initial' })
    nameless = member(first: '', last: '', email: 'nora.login@example.com')
    create(:conversation_participant, conversation: conversation, user: nameless)
    by_anna = first
    by_nameless = write('Von Nora', at: Time.zone.local(2026, 12, 8, 9, 25), as: nameless)

    mail = described_class.conversation_posts(row_for([by_anna, by_nameless]))

    expect(mail.subject).to eq('Neue Nachrichten von Anna A. und nora.login')
    expect(mail.text_part.decoded).to include('Anna A. ·', 'nora.login ·')
    expect(whole(mail)).not_to include('Anna Autorin', 'Unbekannt')
  end

  it 'carries no login address but the recipient’s in To, and the noreply address as Reply-To' do
    other = member(first: 'Cleo', last: 'Dritt', email: 'cleo.login@example.com')
    create(:conversation_participant, conversation: conversation, user: other)
    mail = described_class.conversation_posts(row_for([first, second]))

    expect(mail.to).to eq([reader.email])
    expect(mail.reply_to).to eq(['noreply@www.example.com'])
    expect(mail.from).not_to eq(mail.reply_to)
    expect(whole(mail)).not_to include(author.email, other.email)
    expect(whole(mail).scan(reader.email).size).to eq(mail.encoded.scan(/^To: .*#{Regexp.escape(reader.email)}/).size)
  end

  describe 'the Reply-To' do
    around do |example|
      kept = ENV.fetch(described_class::NOREPLY_ADDRESS_VAR, nil)
      example.run
    ensure
      ENV[described_class::NOREPLY_ADDRESS_VAR] = kept
    end

    it 'is the address the instance names, read at every mail' do
      ENV[described_class::NOREPLY_ADDRESS_VAR] = ' antwortet-nicht@example.org '
      expect(described_class.conversation_posts(row_for([first])).reply_to).to eq(['antwortet-nicht@example.org'])

      ENV[described_class::NOREPLY_ADDRESS_VAR] = ''
      expect(described_class.conversation_posts(row_for([first])).reply_to).to eq(['noreply@www.example.com'])
    end

    it 'names the host of the links without its port' do
      allow(described_class).to receive(:default_url_options).and_return(host: 'localhost:3000', protocol: 'http')

      expect(described_class.conversation_posts(row_for([first])).reply_to).to eq(['noreply@localhost'])
    end

    it 'stays when the organisation sends from an address of its own' do
      organisation.update!(notification_sender_email: 'kontakt@nord.example.com')
      mail = described_class.conversation_posts(row_for([first]))

      expect(mail.from).to eq(['kontakt@nord.example.com'])
      expect(mail.reply_to).to eq(['noreply@www.example.com'])
    end
  end

  it 'carries the message as written, never a translation kept at it' do
    first.keep_translation!(language: 'en', text: 'Here is the state.')
    reader.update!(language_preference: 'en')

    mail = described_class.conversation_posts(row_for([first]))

    expect(whole(mail)).to include('Hier ist der Stand.')
    expect(whole(mail)).not_to include('Here is the state.')
  end

  it 'leaves out a post the recipient no longer reads' do
    reader_row = conversation.conversation_participants.find_by!(user_id: reader.id)
    row = row_for([first])
    reader_row.destroy!

    mail = described_class.conversation_posts(row)

    expect(whole(mail)).not_to include('Hier ist der Stand.')
  end
end
