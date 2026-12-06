# frozen_string_literal: true

require 'rails_helper'

# A message of a conversation in the language of its reader: the kept
# translation, or a new one that is kept from then on. The door and who may
# knock are spec/requests/organisations/conversation_post_translations_spec.rb;
# here the rule of the service itself, with the translator replaced: when it is
# asked, what it is handed, and what is kept of its answer. Every text and
# person here is invented.
RSpec.describe Conversations::PostTranslation, :ci_guard do
  let(:organisation) { create(:organisation) }
  let(:author) { create(:user) }
  let(:reader) { create(:user, organisation: organisation, language_preference: 'de') }
  let(:conversation) { create(:conversation, creator: author) }
  let(:post) do
    create(:conversation_post, conversation: conversation, user: author, body: "Good morning,\n\nhere is the plan.")
  end

  before do
    ActsAsTenant.current_tenant = organisation
    create(:conversation_participant, conversation: conversation, user: reader)
  end
  after { ActsAsTenant.current_tenant = nil }

  def result_of(status, text: nil)
    Translations::Draft::Result.new(status: status, text: text, availability: nil)
  end

  def translator_answers(result)
    allow(Translations::Draft).to receive(:call).and_return(result)
  end

  def translate(as: reader)
    described_class.call(post: post, user: as, recipient: 'shown')
  end

  it 'hands the translator the plain text of the message, the reader, their language and the organisation of the post' do
    translator_answers(result_of(:ok, text: 'Guten Morgen'))

    translate

    expect(Translations::Draft).to have_received(:call).once.with(
      organisation: organisation, user: reader, text: "Good morning,\n\nhere is the plan.", target: 'de', expected_recipient: 'shown'
    )
  end

  it 'answers the translation and keeps it at the message under the language of the reader' do
    translator_answers(result_of(:ok, text: 'Guten Morgen'))

    result = translate

    expect(result).to be_ok
    expect(result.text).to eq('Guten Morgen')
    expect(ConversationPost.find(post.id).translations).to eq('de' => 'Guten Morgen')
  end

  it 'answers a kept translation without asking the translator' do
    post.keep_translation!(language: 'de', text: 'Guten Morgen')
    allow(Translations::Draft).to receive(:call)

    result = translate

    expect(result).to be_ok
    expect(result.text).to eq('Guten Morgen')
    expect(Translations::Draft).not_to have_received(:call)
  end

  it 'asks the translator for a language that is not kept yet' do
    post.keep_translation!(language: 'de', text: 'Guten Morgen')
    translator_answers(result_of(:ok, text: 'Bonjour'))
    allow(reader).to receive(:language_preference).and_return('fr')

    expect(translate.text).to eq('Bonjour')
    expect(Translations::Draft).to have_received(:call).with(hash_including(target: 'fr'))
    expect(ConversationPost.find(post.id).translations).to eq('de' => 'Guten Morgen', 'fr' => 'Bonjour')
  end

  it 'answers the translation that was kept first when another reader was faster' do
    translator_answers(result_of(:ok, text: 'Morgen!'))
    allow(Translations::Draft).to receive(:call) do
      ConversationPost.find(post.id).keep_translation!(language: 'de', text: 'Guten Morgen')
      result_of(:ok, text: 'Morgen!')
    end

    expect(translate.text).to eq('Guten Morgen')
    expect(ConversationPost.find(post.id).translations).to eq('de' => 'Guten Morgen')
  end

  it 'rechecks the cache inside the lock after a concurrent reader filled it' do
    held = post
    ConversationPost.find(held.id).keep_translation!(language: 'de', text: 'Guten Morgen')
    allow(Translations::Draft).to receive(:call)

    expect(translate.text).to eq('Guten Morgen')
    expect(Translations::Draft).not_to have_received(:call)
  end

  it 'answers not found if the conversation disappears while the provider runs' do
    allow(Translations::Draft).to receive(:call) do
      Conversation.where(id: conversation.id).delete_all
      result_of(:ok, text: 'Guten Morgen')
    end

    expect { translate }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it 'checks access again after the provider responds' do
    allow(Translations::Draft).to receive(:call) do
      Membership.where(organisation: organisation, user: reader).update_all(active: false)
      result_of(:ok, text: 'Guten Morgen')
    end

    expect { translate }.to raise_error(ActiveRecord::RecordNotFound)
    expect(post.reload.translations).to be_nil
  end

  context 'with two readers on independent connections', :real_transactions do
    it 'waits for the paid call and reuses the result' do
      org = organisation
      readers = [reader, create(:conversation_participant, conversation: conversation).user]
      copies = [post, ConversationPost.find(post.id)]
      entered = Queue.new
      release = Queue.new
      backends = Queue.new
      workers = []
      allow(Translations::Draft).to receive(:call) do
        entered << true
        release.pop
        result_of(:ok, text: 'Ein Ergebnis')
      end

      readers.each_with_index do |person, index|
        workers << Thread.new do
          ApplicationRecord.connection_pool.with_connection do |connection|
            backends << connection.select_value('SELECT pg_backend_pid()')
            ActsAsTenant.with_tenant(org) { described_class.call(post: copies.fetch(index), user: person, recipient: 'shown') }
          end
        end
        Timeout.timeout(10) { entered.pop } if index.zero?
      end

      Timeout.timeout(10) do
        backends.pop
        waiting = backends.pop
        sleep 0.01 until ApplicationRecord.connection.select_value('SELECT cardinality(pg_blocking_pids($1))', 'Waiting reader', [waiting]).positive?
      end
      release << true
      expect(workers.map { |worker| Timeout.timeout(10) { worker.value.text } }).to eq(['Ein Ergebnis'] * 2)
      expect(Translations::Draft).to have_received(:call).once
    ensure
      workers&.each do |worker|
        release << true
        worker.join(10) || worker.kill
      end
    end
  end

  (Translations::Draft::STATUSES - %i[ok]).each do |status|
    it "hands a refusal on as it came and keeps nothing: #{status}" do
      refusal = result_of(status)
      translator_answers(refusal)

      expect(translate).to equal(refusal)
      expect(ConversationPost.find(post.id).translations).to be_nil
    end
  end

  it 'has nothing to translate in a system entry' do
    entry = create(:conversation_post, :system, conversation: conversation, user: author)

    result = described_class.call(post: entry, user: reader, recipient: 'shown')

    expect(result.status).to eq(:blank)
    expect(ConversationPost.find(entry.id).translations).to be_nil
  end
end
