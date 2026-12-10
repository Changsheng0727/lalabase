# frozen_string_literal: true

require 'rails_helper'

# What: the page of the app seats of a billing account (/billing/:id/app_seats),
#   and its section on the account page.
# Type: request spec.
# Why: the page hands out something the account pays for, above the organisations
#   and without a tenant. Three things fail silently there:
#   1. An account admin of one bundled organisation sees or moves the people of
#      another one. The account bundles organisations of different customers.
#   2. The page tells somebody without a right that an account has booked seats.
#   3. The line about the app tells more about a person's devices than one date.
RSpec.describe 'BillingAccounts::AppSeats', :app_seats, :ci_guard, type: :request do
  let(:account) { create(:account, name: 'Beispiel Verbund') }
  let(:organisation) { create(:organisation, account: account, name: 'Alpha Werk') }
  let(:sibling) { create(:organisation, account: account, name: 'Beta Werk') }
  let(:owner) { owner_of(account, user: person_named('Olga', 'Inhaberin')) }
  let(:admin) { account_admin(organisation, user: person_named('Arno', 'Admin')) }

  def person_named(first_name, last_name)
    create(:user, first_name: first_name, last_name: last_name)
  end

  def seats_page
    billing_account_app_seats_path(account)
  end

  def roster_text
    Nokogiri::HTML(response.body).at_css('#app_seats_roster').text.squish
  end

  def row_of(person)
    Nokogiri::HTML(response.body).at_css("#app_seat_person_#{person.id}")
  end

  # The same row inside the template of a Turbo Stream answer.
  def row_of_stream(person)
    Nokogiri::HTML.fragment(response.body[%r{<template>(.*)</template>}m, 1]).at_css("#app_seat_person_#{person.id}")
  end

  # A 404 in a request spec is the debug page of Rails, and it ends the session.
  def expect_not_found(as:)
    expect(response).to have_http_status(:not_found)
    sign_in as
  end

  describe 'who reaches the page' do
    let!(:alpha_person) { paid_member(organisation, user: person_named('Ada', 'Alpha')) }
    let!(:beta_person) { paid_member(sibling, user: person_named('Bela', 'Beta')) }

    before { book_seats(account, seats: 3) }

    it 'shows the owner every paid person of the account, without a membership anywhere' do
      expect(owner.memberships).to be_empty
      sign_in owner

      get seats_page

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Ada Alpha', 'Bela Beta', 'Alpha Werk', 'Beta Werk')
    end

    it 'shows an account admin the people of their own organisations and nobody else' do
      give_seat(account, beta_person, by: owner)
      give_seat(account, alpha_person, by: owner)
      sign_in admin

      get seats_page

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Ada Alpha', 'Arno Admin')
      expect(response.body).not_to include('Bela Beta')
      expect(response.body).not_to include('Beta Werk')
      expect(response.body).not_to include(beta_person.id)
    end

    # The whole number is the account's, so the admin can see that seats are
    # gone; whose they are stays with the other organisation.
    it 'tells an account admin the whole number and that a seat is assigned in another organisation, without a name' do
      give_seat(account, beta_person, by: owner)
      give_seat(account, alpha_person, by: owner)
      sign_in admin

      get seats_page

      expect(roster_text).to include('2 von 3 vergeben')
      expect(roster_text).to include('1 Platz ist außerhalb deiner Organisationen vergeben.')

      get seats_page, params: { locale: 'en' }
      expect(roster_text).to include('1 seat is assigned outside your organisations.')
    end

    # Deactivated here, a paid user there: the seat is used through the other
    # organisation, and neither the name nor the date of the app is this admin's.
    it 'does not show an account admin a former member who uses the seat through another organisation' do
      former = paid_member(sibling, user: person_named('Fenja', 'Frueher'))
      paid_member(organisation, user: former, active: false)
      give_seat(account, former, by: owner, through: sibling)
      create(:personal_access_token, :app_session, user: former, last_used_at: 2.days.ago)
      sign_in admin

      get seats_page

      expect(response.body).not_to include('Fenja Frueher')
      expect(response.body).not_to include(former.id)
      expect(roster_text).to include('1 Platz ist außerhalb deiner Organisationen vergeben.')

      expect { delete billing_account_app_seat_path(account, former.id) }.not_to change(AppSeat, :count)
      expect(response).to have_http_status(:not_found)
    end

    # A removed member has no row left, and the seat stays taken.
    it 'shows the seat of a removed member to the owner, marked, and to an account admin as a number' do
      removed = person_named('Rune', 'Entfernt')
      give_seat(account, removed, by: owner)
      sign_in admin

      get seats_page
      expect(response.body).not_to include('Rune Entfernt')
      expect(roster_text).to include('1 von 3 vergeben', '1 Platz ist außerhalb deiner Organisationen vergeben.')

      sign_in owner
      get seats_page
      expect(row_of(removed).text).to include('Rune Entfernt', 'Zählt nicht: kein bezahlter Nutzer mehr.')
    end

    it 'lets an account admin release the seat of a removed member, given through their organisation' do
      single = create(:account)
      only = create(:organisation, account: single)
      only_admin = account_admin(only)
      book_seats(single, seats: 2)
      removed = person_named('Rune', 'Entfernt')
      give_seat(single, removed, by: owner_of(single), through: only)
      sign_in only_admin

      get billing_account_app_seats_path(single)
      expect(row_of(removed).text).to include('Rune Entfernt', 'Kein bezahlter Nutzer deiner Organisationen mehr.')

      expect { delete billing_account_app_seat_path(single, removed.id) }.to change(AppSeat, :count).by(-1)
    end

    # The people of an organisation that moved to another account keep their
    # seats here and have no row left in this account. The admin of what stays
    # reaches every organisation that is left, and still reads no name of theirs.
    it 'does not name the people of an organisation that moved away to the admin of the one that stays' do
      give_seat(account, beta_person, by: owner, through: sibling)
      sibling.update_columns(account_id: create(:account).id)
      sign_in admin

      get seats_page
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('Bela Beta')
      expect(roster_text).to include('1 Platz ist außerhalb deiner Organisationen vergeben.')

      expect { delete billing_account_app_seat_path(account, beta_person.id) }.not_to change(AppSeat, :count)
      expect(response).to have_http_status(:not_found)
    end

    # A guest here, paid through the other organisation: listed, the admin
    # would learn that the person is paid elsewhere in the account.
    it 'does not show an account admin a guest of theirs who is a paid user through another organisation' do
      guest_member(organisation, user: beta_person)
      sign_in admin

      get seats_page
      expect(response).to have_http_status(:ok)
      expect(row_of(alpha_person)).to be_present
      expect(response.body).not_to include('Bela Beta')

      expect { post seats_page, params: { user_id: beta_person.id } }.not_to change(AppSeat, :count)
      expect(response).to have_http_status(:not_found)
    end

    # A seat given through this organisation stays the admin's to release when
    # its holder is a paid user only through the other organisation now. The
    # row must read as it does for a holder who is paid nowhere: anything else
    # tells the admin that the person is paid elsewhere in the account.
    it 'tells an account admin nothing about a holder who is a paid user only through another organisation now' do
      give_seat(account, alpha_person, by: owner, through: organisation)
      ActsAsTenant.with_tenant(organisation) { alpha_person.memberships.find_by!(organisation: organisation).update!(active: false) }
      paid_member(sibling, user: alpha_person)
      create(:personal_access_token, :app_session, user: alpha_person, last_used_at: 2.days.ago)
      nowhere = person_named('Nora', 'Nirgends')
      give_seat(account, nowhere, by: owner, through: organisation)
      sign_in admin

      get seats_page

      notice = 'Kein bezahlter Nutzer deiner Organisationen mehr. Der Platz bleibt belegt, bis du ihn freigibst.'
      expect(row_of(alpha_person).text.squish).to eq("Ada Alpha Alpha Werk #{notice} App-Platz")
      expect(row_of(nowhere).text.squish).to eq("Nora Nirgends #{notice} App-Platz")
      expect(response.body).not_to include('Beta Werk', 'Zählt nicht')

      get seats_page, params: { locale: 'en' }
      expect(row_of(alpha_person).text).to include('No longer a paid user of your organisations. The seat stays taken until you release it.')

      sign_in owner
      get seats_page
      expect(row_of(alpha_person).text).not_to include('Zählt nicht', 'Kein bezahlter Nutzer')
      expect(row_of(nowhere).text).to include('Zählt nicht: kein bezahlter Nutzer mehr.')
    end

    it 'sends a visitor without a session to the sign-in, for the page and for both writes' do
      get seats_page
      expect(response).to redirect_to(new_user_session_path)

      expect { post seats_page, params: { user_id: alpha_person.id } }.not_to change(AppSeat, :count)
      expect(response).to redirect_to(new_user_session_path)

      give_seat(account, alpha_person, by: owner)
      expect { delete billing_account_app_seat_path(account, alpha_person.id) }.not_to change(AppSeat, :count)
      expect(response).to redirect_to(new_user_session_path)
    end

    it 'tells an account admin that the seats are for people of their organisations' do
      sign_in admin
      get seats_page
      expect(response.body).to include('wer aus deinen Organisationen einen Platz bekommt')

      sign_in owner
      get seats_page
      expect(response.body).not_to include('wer aus deinen Organisationen einen Platz bekommt')
      expect(response.body).to include('wer in einer Organisation dieses Kontos')
    end

    it 'does not name a person of another organisation to an account admin who asks by id' do
      give_seat(account, beta_person, by: owner)
      sign_in admin

      expect { post seats_page, params: { user_id: beta_person.id } }.not_to change(AppSeat, :count)
      expect_not_found(as: admin)

      expect { delete billing_account_app_seat_path(account, beta_person.id) }.not_to change(AppSeat, :count)
      expect_not_found(as: admin)
      expect(AppSeats::Event.count).to eq(0)
    end

    it 'answers an id that names nobody the same way' do
      sign_in admin

      post seats_page, params: { user_id: SecureRandom.uuid }

      expect(response).to have_http_status(:not_found)
    end

    it 'answers a list where one id belongs like an id that names nobody' do
      sign_in owner

      expect { post seats_page, params: { user_id: [alpha_person.id] } }.not_to change(AppSeat, :count)

      expect(response).to have_http_status(:not_found)
    end

    it 'answers a stranger the same for a release' do
      give_seat(account, alpha_person, by: owner)
      sign_in person_named('Fred', 'Fremd')

      expect { delete billing_account_app_seat_path(account, alpha_person.id) }.not_to change(AppSeat, :count)

      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized', locale: :de))
    end

    it 'answers a guest of the account like nobody, for the owner as well' do
      guest = guest_member(organisation, user: person_named('Gero', 'Gast'))
      sign_in owner

      get seats_page
      expect(response).to have_http_status(:ok)
      expect(row_of(alpha_person)).to be_present
      expect(response.body).not_to include('Gero Gast')

      expect { post seats_page, params: { user_id: guest.id } }.not_to change(AppSeat, :count)
      expect(response).to have_http_status(:not_found)
    end

    # Somebody without the right gets what the account page itself answers:
    # nothing that tells whether seats are booked.
    it 'answers a plain member like the account page does' do
      member = paid_member(organisation, user: person_named('Mona', 'Mitglied'))
      sign_in member

      get billing_account_path(account)
      account_page = [response.status, response.location, flash[:alert]]
      get seats_page
      seats_answer = [response.status, response.location, flash[:alert]]

      expect(seats_answer).to eq(account_page)
      expect(seats_answer.first).to eq(302)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized', locale: :de))
      expect(response.body).not_to include('Ada Alpha')
    end

    it 'answers a plain member the same for a write' do
      member = paid_member(organisation, user: person_named('Mona', 'Mitglied'))
      sign_in member

      expect { post seats_page, params: { user_id: alpha_person.id } }.not_to change(AppSeat, :count)

      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized', locale: :de))
    end

    it 'answers the account admin of an organisation of another account like a stranger' do
      foreign_admin = account_admin(create(:organisation, account: create(:account)))
      sign_in foreign_admin

      get seats_page

      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized', locale: :de))
    end
  end

  describe 'an account that has booked no seats' do
    before do
      organisation
      admin
    end

    it 'has no page, for the owner and for an account admin' do
      sign_in owner
      get seats_page
      expect_not_found(as: owner)

      expect { post seats_page, params: { user_id: admin.id } }.not_to change(AppSeat, :count)
      expect(response).to have_http_status(:not_found)

      sign_in admin
      get seats_page
      expect(response).to have_http_status(:not_found)
    end

    it 'has no page once the contract was revoked or is over and no seat is left' do
      create(:app_seat_contract, :revoked, account: account)
      create(:app_seat_contract, account: account, starts_at: 2.months.ago, ends_at: 1.month.ago)
      sign_in owner

      get seats_page

      expect(response).to have_http_status(:not_found)
    end

    it 'has no section on the account page' do
      sign_in owner

      get billing_account_path(account)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(seats_page)
      expect(response.body).not_to include(I18n.t('views.billing_accounts.show.app_seats_heading', locale: :de))
    end

    # The answer to somebody without the right must not depend on the contract.
    it 'answers a plain member as it does on an account with seats' do
      member = paid_member(organisation)
      sign_in member

      get seats_page

      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized', locale: :de))
    end
  end

  # A seat hangs on the account and outlives its contract. Without a page the
  # customer could not release one, and it would count against the next contract
  # from its first day.
  describe 'an account whose contract is over while seats are still taken' do
    let!(:ada) { paid_member(organisation, user: person_named('Ada', 'Alpha')) }
    let!(:bela) { paid_member(organisation, user: person_named('Bela', 'Beta')) }
    let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

    before do
      create(:app_seat_contract, account: account, starts_at: 2.months.ago, ends_at: 1.day.ago)
      give_seat(account, ada, by: owner)
      sign_in owner
    end

    it 'shows who still holds a seat, and nobody else' do
      get seats_page

      expect(response).to have_http_status(:ok)
      expect(roster_text).to include('Dieses Konto hat zurzeit keine App-Plätze gebucht.', '1 Platz ist noch vergeben.')
      expect(row_of(ada)).to be_present
      expect(row_of(bela)).to be_nil
      expect(roster_text).not_to include('von 0 vergeben')
    end

    it 'releases a seat' do
      expect { delete billing_account_app_seat_path(account, ada.id), headers: turbo }
        .to change(AppSeat, :count).by(-1).and change(AppSeats::Event, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('noch bis zu 7 Tage')
    end

    it 'gives no seat' do
      expect { post seats_page, params: { user_id: bela.id }, headers: turbo }.not_to change(AppSeat, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t('services.actors.app_seats.no_contract', locale: :de))
    end

    it 'has no page any more once the last seat is released' do
      delete billing_account_app_seat_path(account, ada.id)

      get seats_page

      expect(response).to have_http_status(:not_found)
    end

    # Without Turbo the answer is a redirect, and the list it led to answered 404.
    it 'leads a page without Turbo to the account once the last seat is released' do
      delete billing_account_app_seat_path(account, ada.id)

      expect(response).to redirect_to(billing_account_path(account))
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t('controllers.billing_accounts.app_seats.released_without_contract',
                                              name: 'Ada Alpha', locale: :de))
    end

    it 'stays on the list without Turbo while another seat is still taken' do
      give_seat(account, bela, by: owner)

      delete billing_account_app_seat_path(account, ada.id)

      expect(response).to redirect_to(seats_page)
    end

    it 'keeps the section on the account page, with the number still taken' do
      get billing_account_path(account)

      expect(response.body).to include(seats_page)
      expect(response.body).to include('Zurzeit sind keine App-Plätze gebucht. Noch vergeben: 1.')
    end
  end

  describe 'the section on the account page' do
    it 'names the numbers and leads to the page' do
      book_seats(account, seats: 3)
      give_seat(account, paid_member(organisation), by: owner)
      sign_in owner

      get billing_account_path(account)

      expect(response.body).to include(seats_page)
      expect(Nokogiri::HTML(response.body).text.squish).to include('App-Plätze: 1 von 3 vergeben, bis auf Weiteres.')
    end

    it 'stands there for an account admin as well' do
      book_seats(account, seats: 3)
      sign_in admin

      get billing_account_path(account)

      expect(response.body).to include(seats_page)
    end
  end

  describe 'what the page says' do
    let!(:ada) { paid_member(organisation, user: person_named('Ada', 'Alpha')) }
    let!(:bela) { paid_member(organisation, user: person_named('Bela', 'Beta')) }
    let!(:cleo) { paid_member(organisation, user: person_named('Cleo', 'Gamma')) }

    before { sign_in owner }

    it 'counts the seats in German and in English' do
      book_seats(account, seats: 3)
      give_seat(account, ada, by: owner)
      give_seat(account, bela, by: owner)

      get seats_page
      expect(roster_text).to include('2 von 3 vergeben', 'bis auf Weiteres')

      get seats_page, params: { locale: 'en' }
      expect(roster_text).to include('2 of 3 assigned', 'until further notice')
    end

    it 'names the last day of a contract with an end' do
      contract = book_seats(account, seats: 3, ends_at: Time.zone.local(2027, 4, 1))

      get seats_page

      expect(roster_text).to include("bis #{I18n.l(contract.last_day, format: :long, locale: :de)}")
    end

    it 'names the first day of a contract that has not started, and seats can be given already' do
      contract = create(:app_seat_contract, :upcoming, account: account, seats: 2)

      get seats_page
      expect(roster_text).to include("ab #{I18n.l(contract.starts_at.to_date, format: :long, locale: :de)}")

      expect { post seats_page, params: { user_id: ada.id } }.to change(AppSeat, :count).by(1)
    end

    it 'names the first and the last day of a contract that has not started and has an end' do
      contract = create(:app_seat_contract, :upcoming, account: account, seats: 2, ends_at: 3.months.from_now)

      get seats_page

      expect(roster_text).to include(I18n.t('views.billing_accounts.app_seats.period.from_until', locale: :de,
                                                                                                  from: I18n.l(contract.starts_at.to_date, format: :long, locale: :de),
                                                                                                  until: I18n.l(contract.last_day, format: :long, locale: :de)))
    end

    # The names of the list and of the notices follow how the viewer chose to
    # read names (the profile's setting), like every list of people does.
    it 'spells the names as the viewer chose' do
      book_seats(account, seats: 3)
      owner.update!(preferences: owner.preferences.merge('name_display' => 'initial_last'))

      get seats_page
      expect(row_of(ada).text.squish).to include('A. Alpha')
      expect(row_of(ada).text).not_to include('Ada Alpha')

      post seats_page, params: { user_id: ada.id }, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
      expect(response.body).to include('A. Alpha hat jetzt einen App-Platz.')

      delete billing_account_app_seat_path(account, ada.id), headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
      expect(response.body).to include('Der App-Platz von A. Alpha ist frei.')
    end

    # E4: the operator lowered the number below what is handed out.
    it 'says so when more seats are taken than booked, and locks the box of every free row' do
      contract = book_seats(account, seats: 3)
      [ada, bela, cleo].each { |person| give_seat(account, person, by: owner) }
      contract.update!(seats: 2)
      dora = paid_member(organisation, user: person_named('Dora', 'Delta'))

      get seats_page

      expect(roster_text).to include('3 von 2 vergeben')
      expect(roster_text).to include(I18n.t('views.billing_accounts.app_seats.over_limit', taken: 3, booked: 2, locale: :de).squish)
      expect(row_of(dora).at_css('[role="checkbox"]')['disabled']).to be_present
      expect(row_of(dora).text).to include('Alle Plätze sind vergeben.')
      expect(row_of(ada).at_css('form [role="checkbox"]')['aria-checked']).to eq('true')
    end

    it 'locks the box of a free row once every seat is taken, with the reason as text' do
      book_seats(account, seats: 1)
      give_seat(account, ada, by: owner)

      get seats_page

      expect(row_of(bela).at_css('[role="checkbox"]')['disabled']).to be_present
      expect(row_of(bela).at_css('form')).to be_nil
      expect(row_of(bela).text).to include('Alle Plätze sind vergeben.')
    end

    # One line for every on/off of the application: a box with a tick, in ink,
    # the box first. Until 2026-12-09 the seat was a capsule with a travelling
    # knob, cobalt while on, the only one of its kind beside the notification
    # settings.
    it 'draws the seat as a box with a tick, the word behind it, and no switch' do
      book_seats(account, seats: 2)
      give_seat(account, ada, by: owner)

      get seats_page

      taken = row_of(ada).at_css('form button[role="checkbox"]')
      free = row_of(bela).at_css('form button[role="checkbox"]')
      expect([taken['aria-checked'], free['aria-checked']]).to eq(%w[true false])
      expect(taken.at_css('span.bg-ink i.bi-check')).to be_present
      expect(free.at_css('i.bi-check')).to be_nil
      [taken, free].each do |button|
        box, word = button.element_children
        expect(box['class'].split).to include('h-4', 'w-4', 'border-2')
        expect(word.text).to eq(I18n.t('views.billing_accounts.app_seats.row.seat', locale: :de))
      end
      page = Nokogiri::HTML(response.body)
      expect(page.css('[role="switch"]')).to be_empty
      expect(page.css("#app_seat_person_#{ada.id} [class*='cobalt']")).to be_empty
    end

    # The seat stays taken and opens nothing, until somebody releases it.
    it 'marks a person with a seat who is no paid user any more' do
      book_seats(account, seats: 3)
      give_seat(account, ada, by: owner)
      ActsAsTenant.with_tenant(organisation) { ada.memberships.find_by!(organisation: organisation).update!(active: false) }

      get seats_page

      expect(row_of(ada).text).to include('Zählt nicht: kein bezahlter Nutzer mehr.')
      expect(row_of(ada).at_css('form [role="checkbox"]')['aria-checked']).to eq('true')
      expect(roster_text).to include('1 von 3 vergeben')
    end

    describe 'the last sign-in of the app' do
      before { book_seats(account, seats: 3) }

      it 'is the newest use of a device token that is still active, and no other token counts' do
        give_seat(account, ada, by: owner)
        newest = 3.days.ago
        create(:personal_access_token, :app_session, user: ada, last_used_at: 9.days.ago)
        create(:personal_access_token, :app_session, user: ada, last_used_at: newest)
        create(:personal_access_token, :app_session, :revoked, user: ada, last_used_at: 2.days.ago)
        create(:personal_access_token, :app_session, :expired, user: ada, last_used_at: 1.day.ago)
        create(:personal_access_token, user: ada, organisations: [organisation], last_used_at: 1.hour.ago)

        get seats_page

        expect(row_of(ada).text.squish)
          .to include("In der App angemeldet: zuletzt am #{I18n.l(newest.to_date, format: :long, locale: :de)}")
      end

      it 'says so when a person with a seat never signed in, or only with a token that is no device' do
        give_seat(account, ada, by: owner)
        create(:personal_access_token, user: ada, organisations: [organisation], last_used_at: 1.hour.ago)
        create(:personal_access_token, :app_session, :revoked, user: ada, last_used_at: 2.days.ago)

        get seats_page

        expect(row_of(ada).text).to include('Zurzeit nicht in der App angemeldet')
      end

      # Signing in makes the token and does not use it yet. The day of the
      # sign-in is the day the app was last used until a request follows.
      it 'takes the day of the sign-in for a device token that was not used yet' do
        give_seat(account, ada, by: owner)
        create(:personal_access_token, :app_session, user: ada, last_used_at: nil)

        get seats_page

        expect(row_of(ada).text.squish)
          .to include("In der App angemeldet: zuletzt am #{I18n.l(Date.current, format: :long, locale: :de)}")
      end

      # "Not yet" would be false for somebody whose device was signed out.
      it 'does not say "not yet" for a person whose only device token has expired' do
        give_seat(account, ada, by: owner)
        create(:personal_access_token, :app_session, :expired, user: ada, last_used_at: 3.days.ago)

        get seats_page

        expect(row_of(ada).text).to include('Zurzeit nicht in der App angemeldet')
        expect(row_of(ada).text).not_to include('Noch nicht')
      end

      it 'says nothing about the app for a person without a seat' do
        create(:personal_access_token, :app_session, user: bela, last_used_at: 1.day.ago)

        get seats_page

        expect(row_of(bela).text).not_to include('angemeldet')
      end

      it 'puts no name, prefix or number of a token into the page' do
        give_seat(account, ada, by: owner)
        tokens = [
          create(:personal_access_token, :app_session, user: ada, name: 'Telefon von Ada', last_used_at: 3.days.ago),
          create(:personal_access_token, :app_session, user: ada, name: 'Tablet im Flur', last_used_at: 5.days.ago)
        ]

        get seats_page

        tokens.each do |token|
          expect(response.body).not_to include(token.name)
          expect(response.body).not_to include(token.token_prefix)
          expect(response.body).not_to include(token.id)
        end
        expect(row_of(ada).text).not_to match(/Gerät|device/i)
      end
    end

    it 'reads the list in the same number of statements for two people and for eight' do
      book_seats(account, seats: 20)
      give_seat(account, ada, by: owner)
      few = count_statements { get seats_page }
      6.times do |index|
        person = paid_member(organisation, user: person_named("Person#{index}", 'Weiter'))
        give_seat(account, person, by: owner)
        create(:personal_access_token, :app_session, user: person, last_used_at: index.days.ago)
      end

      many = count_statements { get seats_page }

      expect(many).to eq(few)
    end

    def count_statements(&)
      count = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached]
      end
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
      count
    end
  end

  describe 'giving and releasing a seat' do
    let!(:ada) { paid_member(organisation, user: person_named('Ada', 'Alpha')) }
    let!(:bela) { paid_member(organisation, user: person_named('Bela', 'Beta')) }
    let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

    before { book_seats(account, seats: 1) }

    it 'gives a seat and draws the list again' do
      sign_in owner

      expect { post seats_page, params: { user_id: ada.id }, headers: turbo }
        .to change(AppSeat, :count).by(1).and change(AppSeats::Event, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/vnd.turbo-stream.html')
      expect(response.body).to include('<turbo-stream action="replace" target="app_seats_roster">')
      expect(response.body).to include('1 von 1 vergeben', 'Ada Alpha hat jetzt einen App-Platz.')
      expect(AppSeat.last).to have_attributes(account_id: account.id, user_id: ada.id, assigned_by_id: owner.id)
    end

    it 'lets an account admin give a seat to a person of their organisation' do
      sign_in admin

      expect { post seats_page, params: { user_id: ada.id }, headers: turbo }.to change(AppSeat, :count).by(1)

      expect(AppSeats::Event.last).to have_attributes(user_id: ada.id, action: 'assigned', acted_by_id: admin.id)
    end

    it 'refuses a seat when all are taken, and says why' do
      give_seat(account, ada, by: owner)
      sign_in owner

      expect { post seats_page, params: { user_id: bela.id }, headers: turbo }.not_to change(AppSeat, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t('services.actors.app_seats.no_seat_left', locale: :de))
      expect(response.body).to include('role="alert"')
    end

    it 'releases a seat and says how long the app may go on' do
      give_seat(account, ada, by: owner)
      sign_in owner

      expect { delete billing_account_app_seat_path(account, ada.id), headers: turbo }
        .to change(AppSeat, :count).by(-1).and change(AppSeats::Event, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('0 von 1 vergeben', 'noch bis zu 7 Tage')
      expect(AppSeats::Event.last).to have_attributes(user_id: ada.id, action: 'released', acted_by_id: owner.id)
    end

    it 'answers a page without Turbo with a redirect to the list' do
      sign_in owner

      post seats_page, params: { user_id: ada.id }

      expect(response).to redirect_to(seats_page)
      expect(flash[:notice]).to include('Ada Alpha')
    end

    it 'gives the box that was used the focus back' do
      sign_in owner

      post seats_page, params: { user_id: ada.id }, headers: turbo

      fragment = Nokogiri::HTML.fragment(response.body[%r{<template>(.*)</template>}m, 1])
      expect(fragment.css('[autofocus]').map { |node| node.ancestors('li').first['id'] }).to eq(["app_seat_person_#{ada.id}"])
    end

    # Turbo focuses the first `[autofocus]` it can focus; a disabled box is
    # none. Without one the focus falls to the page's body, and a keyboard user
    # starts again from the top.
    def focused_after_answer
      fragment = Nokogiri::HTML.fragment(response.body[%r{<template>(.*)</template>}m, 1])
      fragment.css('[autofocus]').reject { |node| node.matches?('[disabled]') }
    end

    it 'gives the message the focus when the box comes back locked' do
      give_seat(account, ada, by: owner)
      sign_in owner

      post seats_page, params: { user_id: bela.id }, headers: turbo

      expect(row_of_stream(bela).at_css('[role="checkbox"]')['disabled']).to be_present
      expect(focused_after_answer.map { |node| [node['role'], node['tabindex']] }).to eq([%w[alert -1]])
    end

    it 'gives the message the focus when the released row is gone' do
      former = guest_member(organisation, user: person_named('Gero', 'Gast'))
      give_seat(account, former, by: owner)
      sign_in owner

      delete billing_account_app_seat_path(account, former.id), headers: turbo

      expect(response).to have_http_status(:ok)
      expect(row_of_stream(former)).to be_nil
      expect(focused_after_answer.map { |node| [node['role'], node['tabindex']] }).to eq([%w[status -1]])
    end
  end
end
