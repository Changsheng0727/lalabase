# frozen_string_literal: true

require 'rails_helper'

# The translate button and its language list (markup only; the browser spec
# spec/system/conversation_translate_spec.rb clicks it). Pinned here: the
# language it starts with, that every offered language is in the list under a
# name in the reader's language, and that nothing in it submits the form it
# stands in.
RSpec.describe Neo::Translate::ControlComponent, type: :component do
  def render_for(language_preference)
    render_inline(described_class.new(user: build(:user, language_preference: language_preference)))
  end

  def checked = page.all('[role="menuitemradio"][aria-checked="true"]').map { |option| option['data-code'] }

  def translate_button = page.find('[data-neo-translate-target="button"]')

  # The button shows the code and is NAMED by the language: it carries no word.
  it 'starts with English for somebody who reads German' do
    render_for('de')

    expect(checked).to eq(%w[en])
    expect(page).to have_css('[data-neo-translate-target="language"]', exact_text: 'EN')
    expect(translate_button['aria-label']).to eq('Auf Englisch übersetzen')
    expect(translate_button['title']).to eq('Auf Englisch übersetzen')
  end

  it 'starts with German for somebody who reads English' do
    I18n.with_locale(:en) { render_for('en') }

    expect(checked).to eq(%w[de])
    expect(page).to have_css('[data-neo-translate-target="language"]', exact_text: 'DE')
    expect(translate_button['aria-label']).to eq('Translate into German')
  end

  # A written name made the control as wide as its longest language.
  it 'shows no language by its name outside the list' do
    render_for('de')

    expect(translate_button.text.strip).to eq('EN')
    expect(page.find('[data-neo-translate-target="trigger"]').text.strip).to eq('')
  end

  # The gear has no word either: its name says what it opens.
  it 'names the gear, in both languages' do
    render_for('de')

    gear = page.find('[data-neo-translate-target="trigger"]')
    expect(gear['aria-label']).to eq('Übersetzung einstellen')
    expect(gear['title']).to eq('Übersetzung einstellen')
    expect(gear['aria-haspopup']).to eq('menu')
    expect(I18n.t('components.translate.settings', locale: :en, raise: true)).to eq('Translation settings')
  end

  it 'lists every language the door takes, each once, under a name of its own' do
    render_for('de')

    options = page.all('[role="menuitemradio"]')
    expect(options.map { |option| option['data-code'] }).to eq(Translations::Languages.codes)
    expect(options.map { |option| option['data-label'] }.uniq.size).to eq(Translations::Languages.codes.size)
    expect(options.map { |option| option['data-label'] }).to all(be_present)
  end

  it 'names every language in both languages of the interface' do
    %i[de en].each do |locale|
      Translations::Languages.codes.each do |code|
        expect(I18n.t("components.translate.languages.#{code}", locale: locale, raise: true)).to be_present
      end
    end
  end

  # The control stands inside a form whose Enter sends: a button without a
  # type would send the message instead of translating it.
  it 'holds no button that submits' do
    render_for('de')

    expect(page.all('button').map { |button| button['type'] }).to all(eq('button'))
  end

  # One control of two parts: the part that translates and, joined to its
  # right, the gear that opens the settings.
  it 'stands as one group: the translate part first, the gear behind it' do
    render_for('de')

    group = page.find('[role="group"][aria-label="Übersetzen"]')
    expect(group['aria-label']).to eq('Übersetzen')
    parts = group.all('[data-neo-translate-target="button"], [data-neo-translate-target="trigger"]')
    expect(parts.map { |part| part['data-neo-translate-target'] }).to eq(%w[button trigger])
    expect(group).to have_css('[role="menu"]', visible: :all)
  end

  it 'hands the page the name of the button with a marker for the language' do
    render_for('de')

    expect(translate_button['data-label-template']).to eq('Auf {language} übersetzen')
  end
end
