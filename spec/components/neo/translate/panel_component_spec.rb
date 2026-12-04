# frozen_string_literal: true

require 'rails_helper'

# The line under a field with a translate button, and the place of its notice.
# Pinned here: the page's sentences travel as data (the script holds no text),
# each exists, and the line is there from the start so nothing moves when it
# is filled.
RSpec.describe Neo::Translate::PanelComponent, type: :component do
  before { render_inline(described_class.new) }

  let(:line) { page.find('[data-neo-translate-target="line"]') }

  it 'starts as a line that says nothing and keeps its height' do
    expect(page.find('[data-neo-translate-target="recipient"]', visible: :all).text.strip).to be_empty
    %w[status message].each do |part|
      expect(page.find(%([data-neo-translate-target="#{part}"]), visible: :all)[:class]).to include('hidden')
    end
    expect(line[:class]).to include('min-h-5')
    expect(line[:role]).to eq('status')
  end

  it 'hands the script every sentence it shows' do
    expect(line['data-translated-template']).to eq('Auf {language} übersetzt.')
    expect(line['data-busy-text']).to eq(I18n.t('components.translate.busy', raise: true))
    expect(line['data-missing-source-text']).to eq(I18n.t('components.translate.missing_organisation', raise: true))
    expect(line['data-empty-text']).to eq(I18n.t('services.translations.blank', raise: true))
    expect(line['data-failed-text']).to eq(I18n.t('services.translations.failed', raise: true))
    expect(line['data-throttled-text']).to eq(I18n.t('services.translations.throttled', raise: true))
  end

  it 'offers the way back as a button that does not submit, hidden until there is a translation' do
    expect(page).to have_css('[data-neo-translate-target="status"].hidden', visible: :all)
    restore = page.find('button', text: I18n.t('components.translate.restore', raise: true), visible: :all)
    expect(restore['type']).to eq('button')
  end

  it 'holds an empty, hidden place for the notice' do
    notice = page.find('[data-neo-translate-target="notice"]', visible: :all)

    expect(notice[:class]).to include('hidden')
    expect(notice.text.strip).to be_empty
  end
end
