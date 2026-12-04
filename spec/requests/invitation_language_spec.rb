# frozen_string_literal: true

require 'rails_helper'

# An invitation carries the language its inviter chose. The mail is written in it, and the
# two pages that take the token (the acceptance page and the sign-up form) open in it.
#
# It is a default, not a choice: `?locale=`, a language chosen earlier in this session and
# the profile of a signed-in account all win, and nothing of it reaches the session or the
# next request. A language somebody else picked must not stick to a browser.
RSpec.describe 'The language of an invitation', type: :request do
  include ActiveJob::TestHelper

  let(:organisation) { create(:organisation) }
  let(:inviter) { create(:user) }
  let(:invited_email) { 'ines.neu@example.com' }
  let(:password) { 'securePassword1!' }
  let(:invitation_locale) { 'en' }
  let(:invitation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:invitation, organisation: organisation, email: invited_email, inviter: inviter, sent_at: 1.hour.ago,
                          locale: invitation_locale)
    end
  end
  let(:german_browser) { { 'HTTP_ACCEPT_LANGUAGE' => 'de-DE,de;q=0.9' } }
  let(:english_browser) { { 'HTTP_ACCEPT_LANGUAGE' => 'en-GB,en;q=0.9' } }

  def acceptance_page(token: invitation.token, **query)
    organisation_accept_invitation_path(organisation_id: organisation.id, token: token, **query)
  end

  def sign_up_page(token: invitation.token, **query)
    new_user_registration_path(token: token, **query)
  end

  def page
    Nokogiri::HTML(response.body)
  end

  # The language of the page itself. The status is part of the answer: an error page
  # has a language of its own and would be read for the page that was asked for.
  def page_language
    expect(response).to have_http_status(:ok)
    page.at_css('html')['lang']
  end

  def accept_on_the_page(headers: {}, password_confirmation: password)
    patch acceptance_page, headers: headers, params: {
      invitation: { token: invitation.token, password: password, password_confirmation: password_confirmation,
                    first_name: 'Otto', last_name: 'Neuling',
                    terms_accepted: '1' }
    }
  end

  def sign_up_with_the_token(headers: {}, password_confirmation: password)
    post user_registration_path, headers: headers, params: {
      token: invitation.token,
      user: { first_name: 'Ines', last_name: 'Neuling', password: password,
              password_confirmation: password_confirmation, terms_accepted: '1' }
    }.merge(bot_trap_params)
  end

  # The form came back with its mistake named: a page, no account, and its language.
  def language_of_the_returned_form
    expect(response).not_to be_redirect
    expect(response.media_type).to eq('text/html')
    expect(invitee).to be_nil
    page.at_css('html')['lang']
  end

  def invitee
    User.find_by(email: invited_email)
  end

  # page => [its address, how its form is sent]
  pages = {
    'the acceptance page' => %i[acceptance_page accept_on_the_page],
    'the sign-up form with a token' => %i[sign_up_page sign_up_with_the_token]
  }.freeze

  pages.each do |name, (address, send_form)|
    describe name do
      it 'opens in English for an English invitation, in a browser that asks for German' do
        get send(address), headers: german_browser

        expect(page_language).to eq('en')
      end

      context 'with a German invitation' do
        let(:invitation_locale) { 'de' }

        it 'opens in German in a browser that asks for English' do
          get send(address), headers: english_browser

          expect(page_language).to eq('de')
        end
      end

      context 'with an invitation that names no language' do
        let(:invitation_locale) { nil }

        it 'follows the browser, as before' do
          get send(address), headers: english_browser

          expect(page_language).to eq('en')
        end
      end

      it 'lets a language in the address win' do
        get send(address, locale: 'de'), headers: english_browser

        expect(page_language).to eq('de')
      end

      it 'lets a language chosen earlier in this session win' do
        get new_user_session_path(locale: 'de')

        get send(address), headers: english_browser

        expect(page_language).to eq('de')
      end

      # A language the application does not offer is no choice: the invitation's stands,
      # and nothing is remembered.
      it 'reads a language in the address that the application does not offer as none' do
        get send(address, locale: 'fr'), headers: german_browser

        expect(page_language).to eq('en')
        expect(session[:public_locale]).to be_nil
      end

      # The invitation's language is never remembered: the page after it follows the
      # usual order again.
      it 'leaves nothing behind: no language in the session, and the next page follows the browser' do
        get send(address), headers: german_browser
        expect(page_language).to eq('en')
        expect(session[:public_locale]).to be_nil

        get new_user_session_path, headers: german_browser

        expect(page_language).to eq('de')
      end

      it 'ignores a stored language the application does not know' do
        invitation.update_column(:locale, 'fr')

        get send(address), headers: german_browser

        expect(page_language).to eq('de')
      end

      it 'offers the other language in that language, with a link that keeps the token' do
        get send(address), headers: german_browser

        expect(page_language).to eq('en')
        link = page.at_css('a[hreflang="de"]')
        expect(link.text.strip).to eq(I18n.t('views.organisations.accept_invitations.show.other_language',
                                             locale: :de, language: 'Deutsch'))
        expect(link['lang']).to eq('de')
        query = Rack::Utils.parse_query(URI(link['href']).query)
        expect(query).to include('locale' => 'de', 'token' => invitation.token)
        expect(page.at_css('a[hreflang="en"]')).to be_nil
      end

      it 'opens in the other language behind that link' do
        get send(address, locale: 'de'), headers: english_browser

        expect(page_language).to eq('de')
        expect(page.at_css('a[hreflang="en"]')['href']).to include('locale=en')
      end

      it 'starts a new account in the language of the invitation' do
        send(send_form, headers: german_browser)

        expect(invitee&.language_preference).to eq('en')
      end

      # The person read the page in another language and sent the form from there: the
      # form goes out without a language in its address, and the session holds the choice.
      it 'starts a new account in the language the person chose on the page' do
        get send(address, locale: 'de'), headers: english_browser

        send(send_form, headers: english_browser)

        expect(invitee&.language_preference).to eq('de')
      end

      # The form names the invitation too (the address it posts to, or its hidden
      # field), so a form that comes back with a mistake keeps the language it had.
      it 'answers a form sent with a mistake in the language of the invitation' do
        send(send_form, headers: german_browser, password_confirmation: 'another-password')

        expect(language_of_the_returned_form).to eq('en')
      end

      it 'answers a form sent with a mistake in the language the person chose' do
        get send(address, locale: 'de'), headers: english_browser

        send(send_form, headers: english_browser, password_confirmation: 'another-password')

        expect(language_of_the_returned_form).to eq('de')
      end
    end
  end

  # The demo is written in one language, and that wins before anything else. (Its
  # sign-up form is shut, so only the acceptance page is left to ask.)
  describe 'on the public demo' do
    around do |example|
      flag_was = ENV.fetch(Lalabase::Demo::ENV_FLAG, nil)
      ENV[Lalabase::Demo::ENV_FLAG] = Lalabase::Demo::ENABLED_VALUE
      example.run
    ensure
      ENV[Lalabase::Demo::ENV_FLAG] = flag_was
    end

    let(:invitation_locale) { 'de' }

    it 'keeps the language of the demo on the acceptance page' do
      get acceptance_page, headers: german_browser

      expect(page_language).to eq(Lalabase::Demo::LOCALE.to_s)
      expect(Lalabase::Demo::LOCALE.to_s).not_to eq(invitation_locale)
    end
  end

  # A token is whatever the address holds. Only a text names an invitation; every
  # other shape is no invitation, never an error, and the page follows the usual order.
  describe 'a token that names no invitation' do
    shapes = {
      'an unknown text' => 'nobody-sent-this',
      'a hash' => { 'a' => '1' },
      'a list' => %w[a b],
      'a text with a NUL byte' => "abc\u0000def",
      'nothing' => ''
    }.freeze

    shapes.each do |shape, token|
      it "answers #{shape} on the acceptance page without an error, in the usual language" do
        get acceptance_page(token: token), headers: english_browser

        expect(response).to redirect_to(root_path)
        expect(flash[:notice]).to eq(I18n.t('flash.accept_invitations.invalid_invitation', locale: :en))
      end

      it "answers #{shape} on the sign-up form without an error, in the usual language" do
        get sign_up_page(token: token), headers: english_browser

        expect(page_language).to eq('en')
      end
    end
  end

  # The sign-up form takes a token with NUL bytes in it for the token without them
  # (the database cannot bind such a byte, and the form reads past it). The page that
  # shows an invitation opens in its language, however its token was spelled.
  describe 'a token the sign-up form reads past a NUL byte' do
    before { get sign_up_page(token: "#{invitation.token}\u0000"), headers: german_browser }

    it 'shows the invitation, in its language' do
      expect(page_language).to eq('en')
    end

    # Read from the bytes of the answer: an HTML parser drops a NUL byte by itself, and
    # a browser sends a replacement character in its place, which names no invitation.
    it 'names the token of the invitation in its form, without the byte' do
      expect(response.body).not_to include("\u0000")
      expect(response.body[/<input[^>]*name="token"[^>]*>/]).to include(%(value="#{invitation.token}"))
    end
  end

  # The language is checked when it is named, not at every save: an invitation whose
  # stored language left the configuration can still be accepted, at both doors. The
  # page follows the usual order then, and so does the new account.
  describe 'an invitation whose language the application no longer offers' do
    before { invitation.update_column(:locale, 'fr') }

    it 'is accepted on the acceptance page' do
      accept_on_the_page(headers: german_browser)

      expect(response).to redirect_to(organisation_root_path(organisation_id: organisation.id))
      expect(invitation.reload).to have_attributes(accepted?: true, locale: 'fr')
      expect(invitee.language_preference).to eq('de')
    end

    it 'is accepted on the sign-up form' do
      sign_up_with_the_token(headers: german_browser)

      expect(invitation.reload).to have_attributes(accepted?: true, locale: 'fr')
      expect(invitee.language_preference).to eq('de')
    end
  end

  # An invitation that was accepted or ran out still names its language: both pages
  # still open for its token, and what they answer is said in that language.
  describe 'an invitation that can no longer be accepted' do
    states = { 'was accepted' => { accepted_at: 1.minute.ago }, 'ran out' => { sent_at: 1.year.ago } }.freeze

    states.each do |state, columns|
      context "when it #{state}" do
        before { invitation.update_columns(columns) }

        pages.each do |name, (address, _send_form)|
          it "still opens #{name} in its language, with the link to the other one" do
            get send(address), headers: german_browser

            expect(page_language).to eq('en')
            expect(page.at_css('a[hreflang="de"]')['href']).to include('locale=de')
          end
        end

        it 'refuses a form sent on the acceptance page in its language' do
          accept_on_the_page(headers: german_browser)

          expect(page_language).to eq('en')
          expect(invitee).to be_nil
        end
      end
    end
  end

  describe 'an existing account' do
    let!(:existing_account) do
      create(:user, email: invited_email, language_preference: 'de', password: 'theirOwnPass1!').tap do |user|
        elsewhere = create(:organisation)
        ActsAsTenant.with_tenant(elsewhere) { create(:membership, user: user, organisation: elsewhere) }
      end
    end

    context 'when signed in' do
      before { sign_in existing_account }

      it 'reads the acceptance page in its own language' do
        get acceptance_page, headers: english_browser

        expect(page_language).to eq('de')
      end

      it 'keeps its language when it accepts' do
        patch acceptance_page, params: { invitation: { token: invitation.token, terms_accepted: '1' } }

        expect(Membership.where(user_id: existing_account.id, organisation_id: organisation.id)).to exist
        expect(existing_account.reload.language_preference).to eq('de')
      end
    end

    # On purpose: carrying the invitation's language to the sign-in would take the
    # session or `?locale=`, and both would make it stick to the browser. The page
    # follows the usual order. The one notice above it is the invitation page's: it
    # was written there, in the language the inviter chose for this person, and it
    # travels once.
    it 'is sent to a sign-in that follows the usual order, under a notice the invitation page wrote' do
      get acceptance_page, headers: german_browser

      expect(response).to redirect_to(new_user_session_path)
      expect(session[:public_locale]).to be_nil
      expect(flash[:alert]).to eq(I18n.t('flash.accept_invitations.sign_in_required', locale: :en))

      follow_redirect!(headers: german_browser)

      expect(page_language).to eq('de')
      expect(session[:public_locale]).to be_nil
    end
  end

  describe 'a page that is no invitation page' do
    it 'ignores a token in its address' do
      get new_user_session_path(token: invitation.token), headers: german_browser

      expect(page_language).to eq('de')
    end
  end

  describe 'inviting' do
    let(:admin) { create(:user, language_preference: 'de') }

    before do
      ActsAsTenant.current_tenant = organisation
      @previous_queue_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      create(:membership, organisation: organisation, user: admin, role: create(:admin_role, organisation: organisation))
      sign_in admin
    end

    after do
      ActsAsTenant.current_tenant = nil
      ActiveJob::Base.queue_adapter = @previous_queue_adapter
    end

    def invite(locale: :none, **query)
      form = { email: invited_email }
      form[:locale] = locale unless locale == :none
      post organisation_invitations_path(organisation, **query), params: { invitation: form }
    end

    def sent_invitation
      Invitation.find_by(organisation_id: organisation.id, email: invited_email)
    end

    def language_options
      page.css('select[name="invitation[locale]"] option')
    end

    it 'offers every language by its own name, with the inviter\'s language chosen' do
      get new_organisation_invitation_path(organisation)

      expect(response).to have_http_status(:ok)
      expect(language_options.map { |option| [option['value'], option.text] })
        .to eq([%w[de Deutsch], %w[en English]])
      expect(language_options.select { |option| option['selected'] }.pluck('value')).to eq(['de'])
    end

    it 'chooses English for an inviter who reads the page in English' do
      get new_organisation_invitation_path(organisation, locale: 'en')

      expect(language_options.select { |option| option['selected'] }.pluck('value')).to eq(['en'])
    end

    it 'says under the field what the language does, tied to it' do
      get new_organisation_invitation_path(organisation)

      select = page.at_css('select[name="invitation[locale]"]')
      hint = page.at_css("##{select['aria-describedby']}")
      expect(hint.text.strip).to eq(I18n.t('organisations.invitations.new.locale_hint', locale: :de))
      expect(page.at_css(%(label[for="#{select['id']}"])).text.strip)
        .to eq(I18n.t('organisations.invitations.new.locale_label', locale: :de))
    end

    it 'stores the chosen language and sends one mail' do
      expect { invite(locale: 'en') }.to have_enqueued_mail(InvitationMailer, :invite_email).once

      expect(sent_invitation.locale).to eq('en')
    end

    it 'stores the inviter\'s language when the form names none' do
      invite

      expect(sent_invitation.locale).to eq('de')
    end

    it 'stores the inviter\'s language for an empty value' do
      invite(locale: '')

      expect(sent_invitation.locale).to eq('de')
    end

    it 'stores the language the inviter reads the page in, not only the profile\'s' do
      post organisation_invitations_path(organisation, locale: 'en'), params: { invitation: { email: invited_email } }

      expect(sent_invitation.locale).to eq('en')
    end

    it 'refuses a language the application does not know, and keeps the form' do
      invite(locale: 'fr')

      expect(response).to have_http_status(:unprocessable_content)
      expect(sent_invitation).to be_nil
      expect(enqueued_jobs).to be_empty
      expect(page.at_css('#invitation-errors').text).to include(Invitation.human_attribute_name(:locale))
      expect(language_options.map { |option| option['value'] }).to eq(%w[de en])
    end

    [%w[a b], { 'a' => '1' }].each do |shape|
      it "answers a language sent as #{shape.class.name.downcase} without an error" do
        invite(locale: shape)

        expect(response).to have_http_status(:redirect).or have_http_status(:unprocessable_content)
        expect(sent_invitation&.locale).to eq('de').or be_nil
      end
    end

    it 'sends an invitation again whose language the application no longer offers, in the language of the request' do
      invite(locale: 'en')
      sent_invitation.update_column(:locale, 'fr')
      clear_enqueued_jobs

      expect { post resend_organisation_invitation_path(organisation, sent_invitation) }
        .to have_enqueued_mail(InvitationMailer, :invite_email).once
      expect(response).to have_http_status(:see_other)
      expect(sent_invitation.reload.locale).to eq('fr')
      expect(InvitationMailer.with(invitation: sent_invitation).invite_email.subject)
        .to eq(I18n.t('invitation_mailer.invite_email.subject', locale: :de))
    end

    it 'sends the mail again in the language of the invitation' do
      invite(locale: 'en')
      clear_enqueued_jobs

      expect { post resend_organisation_invitation_path(organisation, sent_invitation) }
        .to have_enqueued_mail(InvitationMailer, :invite_email).once
      expect(InvitationMailer.with(invitation: sent_invitation).invite_email.subject)
        .to eq(I18n.t('invitation_mailer.invite_email.subject', locale: :en))
    end

    # Changing the language of a pending invitation mails nothing by itself. The
    # next "send again" is written in the new language.
    it 'sends the mail again in the new language after the language was changed in the list' do
      invite(locale: 'de')
      clear_enqueued_jobs
      ActionMailer::Base.deliveries.clear

      patch organisation_invitation_path(organisation, sent_invitation), params: { invitation: { locale: 'en' } }

      expect(sent_invitation.locale).to eq('en')
      expect(enqueued_jobs).to be_empty

      perform_enqueued_jobs { post resend_organisation_invitation_path(organisation, sent_invitation) }

      mail = ActionMailer::Base.deliveries.sole
      expect(mail.to).to eq([invited_email])
      expect(mail.subject).to eq(I18n.t('invitation_mailer.invite_email.subject', locale: :en))
      expect(mail.subject).not_to eq(I18n.t('invitation_mailer.invite_email.subject', locale: :de))
    end
  end
end
