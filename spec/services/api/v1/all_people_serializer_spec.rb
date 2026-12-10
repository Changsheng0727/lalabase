# frozen_string_literal: true

require 'rails_helper'

# What: Api::V1::AllPeopleSerializer, the JSON of the people above the organisations for a
#   token (API 1.19): a list of People::AcrossOrganisations and a card of People::MergedCard.
# Why: the values it is handed carry what the web's actions need (the merge, the lanes, what
#   the form would edit, a takeover, whether a source can leave, the picture). None of that
#   may leave through a token, and a row carries no contact details. The serializer copies
#   named keys only, so these examples hand it values that hold all of it and pin every key
#   that comes out. It reads no table: the account of a picture is a double that answers
#   nothing. Since API 1.27.0 the picture leaves as `picture` (Api::V1::PersonRef), here
#   null: the double has no picture.
RSpec.describe Api::V1::AllPeopleSerializer, :ci_guard do
  let(:alpha_id) { '00000000-0000-4000-8000-0000000000a1' }
  let(:beta_id) { '00000000-0000-4000-8000-0000000000a2' }
  let(:account) { double('account of the picture') }
  let(:person_ref) { Api::V1::PersonRef.with_pictures }

  let(:sources) do
    [People::AcrossOrganisations::Source.new(
      organisation_id: alpha_id, organisation_name: 'Alpha Beispiel GmbH', lane: { member_id: 'lane-u1' }, value_count: 2, last_contact_at: nil,
      fields: { id: 'member:u1', name: 'Jana Beispiel', kind: 'member', function: 'Projektleitung', department: nil,
                company: nil, last_contact: nil, email: 'jana@example.com', phone: '+49 30 0000 100', notes: 'Notiz' }
    ),
     People::AcrossOrganisations::Source.new(
       organisation_id: beta_id, organisation_name: 'Beta Muster AG', lane: { person_id: 'lane-p3' }, value_count: 4,
       last_contact_at: Time.zone.local(2026, 11, 27, 17),
       fields: { id: 'person:p3', name: 'Jana Beispiel', kind: 'contact', function: nil, department: 'Einkauf',
                 company: 'Muster Handel', last_contact: { on: '2026-11-27', kind: 'meeting' } }
     )]
  end

  let(:row) do
    People::AcrossOrganisations::Row.new(
      name: 'Jana Beispiel', kind: 'member', function: 'Projektleitung', department: 'Einkauf', company: 'Muster Handel',
      last_contact: { on: '2026-11-27', kind: 'meeting' }, sources: sources, avatar_user: account,
      merge_id: '00000000-0000-4000-8000-0000000000f1', lead: beta_id
    )
  end

  let(:alpha) { { id: alpha_id, name: 'Alpha Beispiel GmbH' } }
  let(:beta) { { id: beta_id, name: 'Beta Muster AG' } }

  def no_statement(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == 'SCHEMA' }
    value = ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
    expect(count).to eq(0)
    value
  end

  describe '.list' do
    it 'gives each row exactly the keys of the contract, its id the address of the first source' do
      result = People::AcrossOrganisations::Result.new(rows: [row], organisations: [alpha, beta], total: 51, page: 2,
                                                       pages: 2, per_page: 50)

      expect(no_statement { described_class.list(result, person_ref: person_ref) }).to eq(
        data: [{
          id: "#{alpha_id}:member:u1", name: 'Jana Beispiel', picture: nil, kind: 'member', function: 'Projektleitung',
          department: 'Einkauf', company: 'Muster Handel', last_contact: { on: '2026-11-27', kind: 'meeting' },
          lead_organisation_id: beta_id,
          sources: [{ id: 'member:u1', kind: 'member', organisation: alpha },
                    { id: 'person:p3', kind: 'contact', organisation: beta }]
        }],
        meta: { page: 2, per_page: 50, total: 51, organisations: [alpha, beta] }
      )
    end

    it 'answers an empty list with its numbers' do
      result = People::AcrossOrganisations::Result.new(rows: [], organisations: [], total: 0, page: 1, pages: 1, per_page: 20)

      expect(described_class.list(result, person_ref: person_ref))
        .to eq(data: [], meta: { page: 1, per_page: 20, total: 0, organisations: [] })
    end

    it 'copies no contact detail, note, lane or merge of a row, and the picture only as picture' do
      json = described_class.row(row, person_ref: person_ref).to_json

      ['jana@example.com', '+49 30 0000 100', 'Notiz', 'lane-u1', 'lane-p3', '0000000000f1'].each do |value|
        expect(json).not_to include(value), value
      end
      expect(json).not_to match(/merge|lane|avatar|value_count|email|phone|notes/)
    end
  end

  describe '.card' do
    let(:card) do
      value_sources = [People::MergedCard::ValueSource.new(organisation_id: beta_id, edit: { person_id: 'p3' }),
                       People::MergedCard::ValueSource.new(organisation_id: alpha_id, edit: nil)]
      People::MergedCard::Card.new(
        address: "#{alpha_id}:member:u1", name: 'Jana Beispiel', kind: 'member', avatar_user: account,
        merge_id: '00000000-0000-4000-8000-0000000000f1', lead: beta_id,
        fields: [
          People::MergedCard::Field.new(key: :name, label: nil, differs: false,
                                        values: [People::MergedCard::Value.new(text: 'Jana Beispiel', kind: nil, sources: value_sources)]),
          People::MergedCard::Field.new(key: 'detail:mobil', label: 'Mobil', differs: true,
                                        values: [People::MergedCard::Value.new(text: '+49 30 0000 101', kind: 'phone',
                                                                               sources: value_sources.first(1))])
        ],
        sources: [
          People::MergedCard::Source.new(organisation_id: alpha_id, organisation_name: 'Alpha Beispiel GmbH', address: 'member:u1',
                                         kind: 'member', name: 'Jana Beispiel', lane: { member_id: 'u1' }, edit: nil, notes: nil,
                                         takeover: nil, detachable: true),
          People::MergedCard::Source.new(organisation_id: beta_id, organisation_name: 'Beta Muster AG', address: 'person:p3',
                                         kind: 'contact', name: 'Jana Beispiel', lane: { person_id: 'p3' },
                                         edit: { person_id: 'p3' }, notes: 'Ab 14 Uhr erreichbar.', takeover: 'p3', detachable: false)
        ],
        last_contact: { on: '2026-11-27', kind: 'meeting', organisation_id: beta_id, organisation_name: 'Beta Muster AG' },
        holdings: [People::MergedCard::Holding.new(organisation_ids: [beta_id], keys: [:phone], notes: true)]
      )
    end

    it 'gives the card exactly the keys of the contract' do
      expect(no_statement { described_class.card(card, person_ref: person_ref) }).to eq(
        data: {
          id: "#{alpha_id}:member:u1", name: 'Jana Beispiel', picture: nil, kind: 'member', lead_organisation_id: beta_id,
          fields: [
            { key: 'name', label: nil, differs: false,
              values: [{ text: 'Jana Beispiel', kind: nil, organisation_ids: [beta_id, alpha_id] }] },
            { key: 'detail:mobil', label: 'Mobil', differs: true,
              values: [{ text: '+49 30 0000 101', kind: 'phone', organisation_ids: [beta_id] }] }
          ],
          sources: [
            { id: 'member:u1', kind: 'member', name: 'Jana Beispiel', notes: nil, organisation: alpha },
            { id: 'person:p3', kind: 'contact', name: 'Jana Beispiel', notes: 'Ab 14 Uhr erreichbar.', organisation: beta }
          ],
          last_contact: { on: '2026-11-27', kind: 'meeting', organisation: beta }
        }
      )
    end

    it 'gives a card without a last contact null for it' do
      expect(described_class.card(card.with(last_contact: nil), person_ref: person_ref).dig(:data, :last_contact)).to be_nil
    end

    it 'copies no merge, holding, lane, edit, takeover or detachable, and the picture only as picture' do
      json = described_class.card(card, person_ref: person_ref).to_json

      expect(json).not_to match(/merge|holding|lane|edit|takeover|detachable|avatar|0000000000f1/)
    end
  end
end
