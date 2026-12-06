# frozen_string_literal: true

require 'rails_helper'

# What: People::AcrossOrganisations, the read of the people list above the organisations
#   (GET /people): the people of every organisation the viewer is an active member of and
#   holds the people right in, as one list.
# Type: Service spec against real rows in two organisations (and a third the viewer left).
# Why:  the list crosses tenants, so everything it must not do is pinned here: read with the
#   tenant lifted, read an organisation without the right or name it, merge two people who
#   only share a name, hand out a record a view could load more from, or read an
#   organisation more than once per request.
RSpec.describe People::AcrossOrganisations, :ci_guard do
  include AllPeopleHelpers

  let(:north) { create(:organisation, name: 'Nord GmbH') }
  let(:south) { create(:organisation, name: 'Sued AG') }
  let(:west) { create(:organisation, name: 'West KG') }
  let(:viewer) { create(:user, first_name: 'Vera', last_name: 'Viewer', email: 'vera@example.com') }
  let(:shared) { create(:user, first_name: 'Mara', last_name: 'Mitglied', email: 'mara@example.com') }

  # A fresh account object per read, as a request has one: the rights caches of User are
  # per instance.
  def list(**options)
    described_class.call(viewer: User.find(viewer.id), **options)
  end

  def names(result)
    result.rows.map(&:name)
  end

  def organisations_of(row)
    row.sources.map(&:organisation_name)
  end

  def row_named(result, name)
    result.rows.find { |row| row.name == name }
  end

  # Every value the result holds, records and plain values alike.
  def leaves(value)
    case value
    when Data then value.to_h.values.flat_map { |inner| leaves(inner) }
    when Hash then value.values.flat_map { |inner| leaves(inner) }
    when Array then value.flat_map { |inner| leaves(inner) }
    else [value]
    end
  end

  # Before the rows below: a row of a member needs the membership. South comes first on
  # purpose: the organisation with the later name is the older one, so the order by name
  # (chips, the first source, the filter) is never the order of creation by accident.
  before do
    Prosopite.pause do
      join_organisation(viewer, south, admin: true)
      join_organisation(viewer, north, admin: true)
      join_organisation(shared, south)
      join_organisation(shared, north)
    end
  end

  let!(:north_row) do
    person_in(north, user: shared, name: 'Mara Mitglied', function: nil, company: nil, department: 'Lager',
                     email: 'mara.lager@example.com', phone: '+49 30 5550100', notes: 'Nur dienstags im Haus.')
  end
  let!(:north_contact) { person_in(north, name: 'Kai Kontakt', function: 'Einkauf', company: 'Nordlicht AG') }
  let!(:south_contact) { person_in(south, name: 'Kai Kontakt', function: 'Vertrieb', company: 'Suedwind AG') }
  let(:west_contact) { person_in(west, name: 'Wanda West') }
  let!(:north_only) do
    person_in(north, name: 'Nora Nord', function: 'Leitung IT', company: 'Hosting AG',
                     email: 'nora@example.com', phone: '+49 30 5550199', notes: 'Bitte nicht vor zehn anrufen.')
  end

  after { ActsAsTenant.current_tenant = nil }

  describe 'the list' do
    it 'holds the people of every organisation, sorted by name, each row with its organisations' do
      result = list

      expect(result.rows.map { |row| [row.name, organisations_of(row)] }).to eq(
        [['Kai Kontakt', ['Nord GmbH']], ['Kai Kontakt', ['Sued AG']], ['Mara Mitglied', ['Nord GmbH', 'Sued AG']],
         ['Nora Nord', ['Nord GmbH']], ['Vera Viewer', ['Nord GmbH', 'Sued AG']]]
      )
      expect(result.total).to eq(5)
      expect(result.organisations).to eq([{ id: north.id, name: 'Nord GmbH' }, { id: south.id, name: 'Sued AG' }])
    end

    it 'makes a member with the same account in two organisations one row with two sources' do
      row = row_named(list, 'Mara Mitglied')

      expect(row.kind).to eq('member')
      expect(row.sources.map { |source| [source.organisation_id, source.lane, source.fields[:id]] }).to eq(
        [[north.id, { person_id: north_row.id }, "member:#{shared.id}"],
         [south.id, { member_id: shared.id }, "member:#{shared.id}"]]
      )
      expect(row.avatar_user).to eq(shared)
    end

    # An empty field of a form is stored as an empty text, not as nothing: it is no value either.
    it 'takes function, department and company from the first source that has one' do
      ActsAsTenant.with_tenant(north) { north_row.update!(function: '') }
      person_in(south, user: shared, name: 'Mara Mitglied', function: 'Beraterin', company: nil, department: 'Vertrieb')

      row = row_named(list, 'Mara Mitglied')

      expect([row.function, row.department, row.company]).to eq(['Beraterin', 'Lager', nil])
    end

    it 'keeps two contacts of the same name in two organisations as two rows' do
      rows = list.rows.select { |row| row.name == 'Kai Kontakt' }

      expect(rows.map { |row| [row.kind, organisations_of(row), row.function] })
        .to eq([['contact', ['Nord GmbH'], 'Einkauf'], ['contact', ['Sued AG'], 'Vertrieb']])
      expect(rows.map { |row| row.sources.first.lane })
        .to eq([{ person_id: north_contact.id }, { person_id: south_contact.id }])
      expect(rows.map(&:avatar_user)).to eq([nil, nil])
    end

    it 'never merges a member with a contact of the same name' do
      person_in(south, name: 'Mara Mitglied', function: 'Empfang', company: nil)

      rows = list.rows.select { |row| row.name == 'Mara Mitglied' }

      expect(rows.map { |row| [row.kind, organisations_of(row)] })
        .to contain_exactly(['member', ['Nord GmbH', 'Sued AG']], ['contact', ['Sued AG']])
    end

    # A deactivated membership: the directory lists that member's row as a contact, and a
    # contact is alone, also when its account is a member elsewhere.
    it 'keeps the row of a former member apart from the member with the same account elsewhere' do
      south_row = person_in(south, user: shared, name: 'Mara Mitglied', function: 'Beraterin', company: nil)
      Membership.find_by!(user: shared, organisation: south).update!(active: false)

      rows = list.rows.select { |row| row.name == 'Mara Mitglied' }

      expect(rows.map { |row| [row.kind, organisations_of(row), row.sources.map(&:lane)] }).to contain_exactly(
        ['member', ['Nord GmbH'], [{ person_id: north_row.id }]],
        ['contact', ['Sued AG'], [{ person_id: south_row.id }]]
      )
    end

    it 'shows the newest last contact of the sources' do
      meeting_in(north, at: 5.days.ago, person: north_row)
      meeting_in(south, at: 2.days.ago, user: shared)

      row = row_named(list, 'Mara Mitglied')

      expect(row.last_contact).to eq(on: 2.days.ago.in_time_zone.to_date.iso8601, kind: 'meeting')
      expect(row_named(list, 'Nora Nord').last_contact).to be_nil
    end
  end

  # The viewer's own merges (PersonGroup): rows of different organisations they declared one
  # human. A merge is held by id against what the directories returned, nothing is loaded
  # from it.
  describe 'the merges of the viewer' do
    def merge_of(owner, *entries)
      create(:person_group, owner: owner).tap do |group|
        entries.each { |organisation, address| create(:person_group_entry, person_group: group, organisation: organisation, **address) }
      end
    end

    def sources_of(result, name)
      result.rows.select { |row| row.name == name }.map { |row| row.sources.map { |source| [source.organisation_name, source.fields[:id]] } }
    end

    it 'makes a group over two organisations one row with two sources, and names the merge' do
      group = merge_of(viewer, [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }])

      result = list

      expect(sources_of(result, 'Kai Kontakt'))
        .to eq([[['Nord GmbH', "person:#{north_contact.id}"], ['Sued AG', "person:#{south_contact.id}"]]])
      expect(row_named(result, 'Kai Kontakt').merge_id).to eq(group.id)
      expect(result.total).to eq(4)
      expect(names(result)).to eq(['Kai Kontakt', 'Mara Mitglied', 'Nora Nord', 'Vera Viewer'])
    end

    it 'shows the merge to its owner alone' do
      merge_of(create(:user), [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }])

      expect(sources_of(list, 'Kai Kontakt').size).to eq(2)
      expect(list.rows.filter_map(&:merge_id)).to be_empty
    end

    it 'names no merge on a row the account rule alone made' do
      result = list

      expect(organisations_of(row_named(result, 'Mara Mitglied'))).to eq(['Nord GmbH', 'Sued AG'])
      expect(result.rows.map(&:merge_id)).to all(be_nil)
    end

    # The union with the account rule: the group names the member in north only, and the
    # same account in south comes along. The member of south has no row: named by account.
    it 'pulls in the same account of another organisation when a group names a member' do
      group = merge_of(viewer, [north, { person_id: north_row.id }], [west, { person_id: west_contact.id }])
      Prosopite.pause { join_organisation(viewer, west, admin: true) }

      row = row_named(list, 'Mara Mitglied')

      expect(row.sources.map { |source| [source.organisation_name, source.fields[:id]] })
        .to eq([['Nord GmbH', "member:#{shared.id}"], ['Sued AG', "member:#{shared.id}"], ['West KG', "person:#{west_contact.id}"]])
      expect(row.merge_id).to eq(group.id)
      expect(names(list)).not_to include('Wanda West')
    end

    # An entry stored by the account (the member had no row when the merge was written)
    # names the member entry, whether that member has a row by now or not.
    it 'matches a member stored by the account, without a row and with one' do
      Prosopite.pause { join_organisation(viewer, west, admin: true) }
      without_row = merge_of(viewer, [south, { user_id: shared.id }], [west, { person_id: west_contact.id }])

      expect(organisations_of(row_named(list, 'Mara Mitglied'))).to eq(['Nord GmbH', 'Sued AG', 'West KG'])
      expect(row_named(list, 'Mara Mitglied').merge_id).to eq(without_row.id)

      without_row.destroy!
      with_row = merge_of(viewer, [north, { user_id: shared.id }], [west, { person_id: west_contact.id }])

      expect(organisations_of(row_named(list, 'Mara Mitglied'))).to eq(['Nord GmbH', 'Sued AG', 'West KG'])
      expect(row_named(list, 'Mara Mitglied').merge_id).to eq(with_row.id)
    end

    context 'when a part of a group cannot be seen' do
      let!(:group) do
        merge_of(viewer, [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }])
      end

      def expect_north_part_alone(result)
        expect(sources_of(result, 'Kai Kontakt')).to eq([[['Nord GmbH', "person:#{north_contact.id}"]]])
        expect(row_named(result, 'Kai Kontakt').merge_id).to be_nil
        expect(leaves(result).grep(String)).not_to include('Sued AG', south.id, south_contact.id, "person:#{south_contact.id}")
        expect(PersonGroupEntry.where(person_group_id: group.id).count).to eq(2)
      end

      it 'shows the visible part as an ordinary row when the people right is gone, and keeps the group' do
        take_people_right(viewer, south)

        result = list

        expect_north_part_alone(result)
        expect(result.total).to eq(4)
      end

      it 'does the same for a deactivated membership, and shows the merge again once it is active' do
        membership = Membership.find_by!(user: viewer, organisation: south)
        membership.update!(active: false)

        expect_north_part_alone(list)

        membership.update!(active: true)

        expect(sources_of(list, 'Kai Kontakt').first.map(&:first)).to eq(['Nord GmbH', 'Sued AG'])
      end

      it 'drops the entry of a deleted row with the row and shows the other one alone' do
        ActsAsTenant.with_tenant(south) { south_contact.destroy! }

        result = list

        expect(sources_of(result, 'Kai Kontakt')).to eq([[['Nord GmbH', "person:#{north_contact.id}"]]])
        expect(row_named(result, 'Kai Kontakt').merge_id).to be_nil
      end
    end

    it 'counts and shows three visible sources of a group of three' do
      Prosopite.pause { join_organisation(viewer, west, admin: true) }
      merge_of(viewer, [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }],
               [west, { person_id: west_contact.id }])

      result = list

      expect(sources_of(result, 'Kai Kontakt').first.map(&:first)).to eq(['Nord GmbH', 'Sued AG', 'West KG'])
      expect(result.total).to eq(4)
    end

    # A member the account rule shows in north AND a contact of north in one group: the
    # merge was written before the member joined north. One source per organisation.
    it 'keeps one source per organisation when the account rule already brought one' do
      merge_of(viewer, [south, { user_id: shared.id }], [north, { person_id: north_contact.id }])

      result = list

      expect(organisations_of(row_named(result, 'Mara Mitglied'))).to eq(['Nord GmbH', 'Sued AG'])
      expect(sources_of(result, 'Kai Kontakt')).to include([['Nord GmbH', "person:#{north_contact.id}"]])
      expect(result.rows.map(&:merge_id)).to all(be_nil)
    end

    # The same collision with a third entry in the group. Which part the group goes to must
    # not depend on the order the entries happen to be stored in (their ids are random):
    # the sources are taken in the order of the organisations' names.
    it 'decides such a collision the same way, whatever order the entries are stored in' do
      Prosopite.pause { join_organisation(viewer, west, admin: true) }
      addresses = [[north, { person_id: north_contact.id }], [south, { user_id: shared.id }], [west, { person_id: west_contact.id }]]

      answers = addresses.permutation.first(6).map do |order|
        group = Prosopite.pause do
          create(:person_group, owner: viewer).tap do |merge|
            order.each_with_index do |(organisation, address), index|
              create(:person_group_entry, person_group: merge, organisation: organisation, created_at: index.minutes.ago, **address)
            end
          end
        end
        result = Prosopite.pause { list }
        group.destroy!
        result.rows.map { |row| [row.name, organisations_of(row), row.merge_id.present?] }
      end

      expect(answers.uniq.size).to eq(1), answers.uniq.inspect
      # North comes first by name: the contact of north takes the group, and the member,
      # who is in north already by the account rule, stays as that rule made them.
      expect(answers.first).to include(['Kai Kontakt', ['Nord GmbH', 'West KG'], true], ['Mara Mitglied', ['Nord GmbH', 'Sued AG'], false])
    end

    # Two merges that want the same place in one person. Which of them gets it is decided
    # by what the viewer sees, never by which was stored first.
    context 'when two merges collide at one person' do
      let(:first_west) { person_in(west, name: 'West Erster') }
      let(:second_west) { person_in(west, name: 'West Zweiter') }

      before { Prosopite.pause { join_organisation(viewer, west, admin: true) } }

      def answers_for(*groups)
        groups.permutation.map do |order|
          stored = Prosopite.pause { order.map { |entries| merge_of(viewer, *entries) } }
          result = Prosopite.pause { list }
          stored.each(&:destroy!)
          result.rows.to_h { |row| [row.name, [organisations_of(row), row.merge_id.present?]] }
        end
      end

      # The account rule makes Mara one person of north and south. One merge joins a western
      # row to her entry of north, another one to her entry of south: the merge whose first
      # source comes first in the list (north) takes the place.
      it 'gives the place to the merge whose first source comes first in the list' do
        answers = answers_for([[north, { person_id: north_row.id }], [west, { person_id: first_west.id }]],
                              [[south, { user_id: shared.id }], [west, { person_id: second_west.id }]])

        expect(answers.uniq.size).to eq(1), answers.uniq.inspect
        expect(answers.first).to include('Mara Mitglied' => [['Nord GmbH', 'Sued AG', 'West KG'], true],
                                         'West Zweiter' => [['West KG'], false])
        expect(answers.first).not_to have_key('West Erster')
      end

      # One entry named twice by the owner: by account in one merge, by its row in another
      # (the row was linked to the member after both were written). Both merges start at
      # the same source. The row wins, as it does when the next merge or the member's
      # leaving settles the two lines.
      it 'gives the place to the merge that names the shared entry by its row' do
        answers = answers_for([[north, { user_id: shared.id }], [west, { person_id: first_west.id }]],
                              [[north, { person_id: north_row.id }], [west, { person_id: second_west.id }]])

        expect(answers.uniq.size).to eq(1), answers.uniq.inspect
        expect(answers.first).to include('Mara Mitglied' => [['Nord GmbH', 'Sued AG', 'West KG'], true],
                                         'West Erster' => [['West KG'], false])
        expect(answers.first).not_to have_key('West Zweiter')
      end
    end

    it 'shows the whole merged person for a search that matches one entry only' do
      merge_of(viewer, [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }])

      result = list(query: 'Suedwind')

      expect(names(result)).to eq(['Kai Kontakt'])
      expect(organisations_of(result.rows.first)).to eq(['Nord GmbH', 'Sued AG'])
      expect(result.rows.first.sources.map { |source| source.fields[:company] }).to eq(['Nordlicht AG', 'Suedwind AG'])
    end

    it 'shows one source and no merge when the list is narrowed to one organisation' do
      merge_of(viewer, [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }])

      row = row_named(list(org: south.id), 'Kai Kontakt')

      expect([organisations_of(row), row.merge_id]).to eq([['Sued AG'], nil])
    end

    it 'reads the merges with one statement, however many there are, and loads no person from them' do
      statements = lambda do
        found = []
        counter = ActiveSupport::Notifications.subscribe('sql.active_record') { |*, payload| found << payload[:sql] }
        list
        ActiveSupport::Notifications.unsubscribe(counter)
        found
      end
      merge_of(viewer, [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }])
      one = statements.call
      Prosopite.pause do
        5.times do |number|
          merge_of(viewer, [north, { person_id: person_in(north, name: "Nord #{number}").id }],
                   [south, { person_id: person_in(south, name: "Sued #{number}").id }])
        end
      end
      six = statements.call

      expect(one.grep(/person_group/).size).to eq(1)
      expect(six.grep(/person_group/).size).to eq(1)
      expect(six.grep(/FROM "people"/).size).to eq(one.grep(/FROM "people"/).size)
      expect(list.total).to eq(9)
    end
  end

  # What Actors::SplitPerson asks after it deleted the lines of one source, under the owner
  # lock: the stored lines read again, the same entries grouped by them, and compared with
  # the WHOLE list as it was shown. Until the review of #197 only the source and the rest of
  # its own person were compared: another person who came apart passed.
  describe '#stands_alone_now?' do
    def merge_of(owner, *entries)
      create(:person_group, owner: owner).tap do |group|
        entries.each { |organisation, address| create(:person_group_entry, person_group: group, organisation: organisation, **address) }
      end
    end

    let!(:kai) do
      Prosopite.pause { join_organisation(viewer, west, admin: true) }
      merge_of(viewer, [north, { person_id: north_contact.id }], [south, { person_id: south_contact.id }],
               [west, { person_id: west_contact.id }])
    end
    let!(:nora) { merge_of(viewer, [north, { person_id: north_only.id }], [south, { person_id: person_in(south, name: 'Nora Nord').id }]) }
    let(:across) { described_class.new(viewer: User.find(viewer.id)) }
    let(:part) { across.part(west.id, "person:#{west_contact.id}") }

    before { across.person_with(part) } # the list as it was shown, read before the write

    it 'holds when the source stands alone and everybody else as shown' do
      PersonGroupEntry.where(person_group_id: kai.id, organisation_id: west.id).delete_all

      expect(across.stands_alone_now?(part)).to be(true)
    end

    it 'does not hold while the source is still joined' do
      expect(across.stands_alone_now?(part)).to be(false)
    end

    it 'does not hold when another person of the list came apart, however alone the source stands' do
      PersonGroupEntry.where(person_group_id: kai.id, organisation_id: west.id).delete_all
      PersonGroupEntry.where(person_group_id: nora.id, organisation_id: south.id).delete_all

      expect(across.stands_alone_now?(part)).to be(false)
    end

    it 'does not hold when the rest of the person came apart as well' do
      PersonGroupEntry.where(person_group_id: kai.id).where.not(organisation_id: north.id).delete_all

      expect(across.stands_alone_now?(part)).to be(false)
    end

    # Review of #197: "as shown before" is what the instance read first. Asked of an
    # instance that read nothing before the write, the check compared the new lines with
    # themselves and held for any person that came apart. It refuses instead.
    it 'refuses to answer when the people as shown were not read before the write' do
      fresh = described_class.new(viewer: User.find(viewer.id))
      fresh_part = fresh.part(west.id, "person:#{west_contact.id}")
      PersonGroupEntry.where(person_group_id: kai.id, organisation_id: west.id).delete_all
      PersonGroupEntry.where(person_group_id: nora.id, organisation_id: south.id).delete_all

      expect { fresh.stands_alone_now?(fresh_part) }.to raise_error(ArgumentError, /before the write/)
    end
  end

  describe 'the search' do
    it 'shows the whole person for a match on one entry: the source of the other organisation too' do
      result = list(query: 'lager')

      expect(names(result)).to eq(['Mara Mitglied'])
      expect(organisations_of(result.rows.first)).to eq(['Nord GmbH', 'Sued AG'])
      expect(result.total).to eq(1)
    end

    # The match may sit on any entry, not only on the one the row takes its name from.
    it 'shows the whole person for a match on the entry of the organisation that comes later by name' do
      person_in(south, user: shared, name: 'Mara Mitglied', function: 'Beraterin', company: nil)

      result = list(query: 'beraterin')

      expect(names(result)).to eq(['Mara Mitglied'])
      expect(organisations_of(result.rows.first)).to eq(['Nord GmbH', 'Sued AG'])
      expect(result.rows.first.function).to eq('Beraterin')
    end

    it 'searches every organisation with the search of its directory' do
      expect(list(query: 'kai').rows.map { |row| organisations_of(row) }).to eq([['Nord GmbH'], ['Sued AG']])
      expect(names(list(query: 'suedwind'))).to eq(['Kai Kontakt'])
      expect(names(list(query: '  NORA '))).to eq(['Nora Nord'])
    end

    it 'finds nothing by a note or by the address a member does not show' do
      expect(names(list(query: 'hosting'))).to eq(['Nora Nord'])
      expect(list(query: 'dienstags').rows).to be_empty
      expect(list(query: 'mara.lager').rows).to be_empty
    end

    it 'answers no match with no row, and still names the organisations' do
      result = list(query: 'niemand')

      expect([result.rows, result.total, result.page, result.pages]).to eq([[], 0, 1, 1])
      expect(result.organisations.pluck(:name)).to eq(['Nord GmbH', 'Sued AG'])
    end
  end

  describe 'a reference is not a right' do
    def expect_north_alone(result)
      expect(names(result)).to eq(['Kai Kontakt', 'Mara Mitglied', 'Nora Nord', 'Vera Viewer'])
      expect(result.rows.flat_map { |row| organisations_of(row) }.uniq).to eq(['Nord GmbH'])
      expect(result.organisations).to eq([{ id: north.id, name: 'Nord GmbH' }])
      expect(leaves(result).grep(String)).not_to include('Sued AG', south.id)
    end

    it 'shows nothing of an organisation where the viewer lacks the people right, and does not name it' do
      take_people_right(viewer, south)
      allow(People::Directory).to receive(:new).and_call_original

      expect_north_alone(list)
      expect(People::Directory).to have_received(:new).once.with(hash_including(organisation: north))
    end

    it 'shows nothing of an organisation where the membership is deactivated, and does not name it' do
      Membership.find_by!(user: viewer, organisation: south).update!(active: false)

      expect_north_alone(list)
    end

    it 'shows a member with view_people what the directory of that organisation shows them' do
      ActsAsTenant.with_tenant(south) do
        role = create(:role, organisation: south)
        create(:permission, role: role, category: 'people', action: 'view_people', allowed: true)
        Membership.find_by!(user: viewer, organisation: south).update!(role: role)
      end

      result = list

      expect(result.organisations.pluck(:name)).to eq(['Nord GmbH', 'Sued AG'])
      expect(result.rows.map { |row| [row.name, organisations_of(row)] })
        .to include(['Kai Kontakt', ['Sued AG']], ['Mara Mitglied', ['Nord GmbH']], ['Vera Viewer', ['Nord GmbH', 'Sued AG']])
    end
  end

  describe 'the organisation filter' do
    it 'narrows to the one organisation `org` names, sources included' do
      result = list(org: south.id)

      expect(result.rows.map { |row| [row.name, organisations_of(row)] })
        .to eq([['Kai Kontakt', ['Sued AG']], ['Mara Mitglied', ['Sued AG']], ['Vera Viewer', ['Sued AG']]])
      expect(result.organisations.pluck(:name)).to eq(['Nord GmbH', 'Sued AG'])
    end

    it 'reads only the organisation it narrows to' do
      allow(People::Directory).to receive(:new).and_call_original

      list(org: south.id.upcase).rows

      expect(People::Directory).to have_received(:new).twice
      expect(list(org: south.id.upcase).rows.flat_map { |row| organisations_of(row) }.uniq).to eq(['Sued AG'])
    end

    it 'reads an empty `org` as no filter' do
      expect(list(org: '').total).to eq(5)
      expect(list(org: nil).total).to eq(5)
    end

    it 'answers one refusal for every organisation the list cannot show' do
      foreign = create(:organisation, name: 'Fremd GmbH')
      Prosopite.pause do
        join_organisation(viewer, west, admin: true, active: false)
        join_organisation(viewer, create(:organisation, name: 'Ohne Recht AG'))
      end
      without_right = viewer.organisations.find_by!(name: 'Ohne Recht AG')

      # The loop repeats the read on purpose; the read itself is watched in the examples around.
      Prosopite.pause do
        [foreign.id, west.id, without_right.id, SecureRandom.uuid, 'oops', [north.id], { 'id' => north.id }, 7].each do |org|
          expect { list(org: org) }.to raise_error(described_class::UnknownOrganisation), org.inspect
        end
      end
      expect(ActsAsTenant.current_tenant).to be_nil
      expect(list(org: north.id).total).to eq(4)
    end
  end

  describe 'paging' do
    before do
      Prosopite.pause do
        (1..51).each { |number| person_in(north, name: format('Anton Beispiel %02d', number)) }
      end
    end

    it 'cuts the page at 50 rows, in the order of the names, and counts what was there before the cut' do
      first = list
      second = list(page: '2')

      expect([first.total, first.page, first.pages, first.per_page]).to eq([56, 1, 2, 50])
      expect(names(first)).to eq((1..50).map { |number| format('Anton Beispiel %02d', number) })
      expect(names(second)).to eq(['Anton Beispiel 51', 'Kai Kontakt', 'Kai Kontakt', 'Mara Mitglied', 'Nora Nord', 'Vera Viewer'])
      expect(second.page).to eq(2)
    end

    it 'holds a page that is no page of the list inside it' do
      pages = Prosopite.pause { ['0', 'abc', '-1', nil, ['2'], '1.5'].map { |page| list(page: page).page } }

      expect(pages).to all(eq(1))
      expect(list(page: '999').page).to eq(2)
      expect(list(page: '99999999999').page).to eq(2)
      expect(list(page: '9' * 40).page).to eq(2)
      expect(list(page: '0002').page).to eq(2)
      expect(list(page: 2).page).to eq(2)
    end

    # The page is cut after the merge, so the last contacts are a second pass: for the
    # entries of the page shown, never for the whole list.
    it 'asks for the last contacts of the rows of the shown page only' do
      asked = []
      allow(People::Lookup::Listing).to receive(:new).and_wrap_original do |original, **arguments|
        original.call(**arguments).tap do |listing|
          allow(listing).to receive(:last_contacts_for).and_wrap_original do |read, entries|
            asked.concat(entries.map(&:plain_name))
            read.call(entries)
          end
        end
      end

      second = list(page: 2)

      expect(asked).to match_array(['Anton Beispiel 51', 'Kai Kontakt', 'Kai Kontakt', 'Mara Mitglied', 'Mara Mitglied',
                                    'Nora Nord', 'Vera Viewer', 'Vera Viewer'])
      expect(names(second)).to include('Anton Beispiel 51')
    end
  end

  describe 'what leaves the read' do
    it 'hands out plain values and no Person: a view has nothing to load more from' do
      values = leaves(list)

      expect(values.grep(Person)).to be_empty
      expect(values.map(&:class).uniq - [String, NilClass, Integer, User]).to be_empty
      expect(values.grep(User)).to contain_exactly(shared, viewer)
      expect(values).to include('Nora Nord', north.id, north_only.id)
    end

    it 'gives a source the fields of a list row: no contact details and no notes' do
      result = list
      plain = leaves(result).grep(String)

      expect(result.rows.flat_map(&:sources).map { |source| source.fields.keys }.uniq)
        .to eq([%i[id name kind function department company last_contact]])
      expect(plain).to include('Leitung IT', 'Hosting AG', 'Lager')
      expect(plain.join("\n")).not_to match(/nora@example\.com|mara\.lager@example\.com|5550199|5550100|anrufen|dienstags/)
    end
  end

  describe 'the tenant' do
    # The rule this read exists for: no read with the tenant lifted. People is tenanted
    # (require_tenant), so a read outside a tenant would raise here, and lifting the tenant
    # is what the read must not need. West is an organisation the viewer left (a deactivated
    # membership): nothing is asked under it either.
    let(:lift) { %w[without tenant].join('_').to_sym }

    it 'reads people and memberships only under the tenant of an organisation the viewer is an active member of' do
      Prosopite.pause do
        join_organisation(viewer, west, admin: true, active: false)
        person_in(west, name: 'Willi West')
      end
      tenants = []
      counter = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        tenants << ActsAsTenant.current_tenant if payload[:sql].match?(/FROM "(people|memberships)"/)
      end
      allow(ActsAsTenant).to receive(lift).and_call_original
      expect(ActsAsTenant.current_tenant).to be_nil

      result = list(query: 'a')

      expect(names(result)).to include('Kai Kontakt', 'Mara Mitglied')
      expect(tenants).not_to be_empty
      expect(tenants.uniq).to contain_exactly(north, south)
      expect(ActsAsTenant).not_to have_received(lift)
      expect(ActsAsTenant.current_tenant).to be_nil
    ensure
      ActiveSupport::Notifications.unsubscribe(counter)
    end

    it 'leaves no tenant behind when the read is refused' do
      expect { list(org: 'oops') }.to raise_error(described_class::UnknownOrganisation)
      expect(ActsAsTenant.current_tenant).to be_nil
    end
  end

  describe 'one directory per organisation and request' do
    def statements
      found = []
      counter = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        found << payload[:sql] unless payload[:name] == 'SCHEMA' || payload[:cached]
      end
      yield
      found
    ensure
      ActiveSupport::Notifications.unsubscribe(counter)
    end

    # Contacts AND members, numbered before their kind and their organisation: sorted by
    # name, the first page then holds contacts and members of both organisations however
    # many there are, so the two runs ask for the same kinds of last contact and only the
    # number of rows differs. A read per contact row or per member row shows as a difference.
    def fill(organisation, count)
      Prosopite.pause do
        ActsAsTenant.with_tenant(organisation) do
          role = create(:role, organisation: organisation)
          count.times do |index|
            number = index.to_s.rjust(2, '0')
            create(:person, organisation: organisation, name: "Anton #{number} Beispiel #{organisation.name}")
            account = create(:user, first_name: 'Anton', last_name: "#{number} Mitglied #{organisation.name}")
            create(:membership, user: account, organisation: organisation, role: role)
          end
        end
      end
    end

    def members_on_page(result)
      result.rows.count { |row| row.kind == 'member' }
    end

    it 'builds one directory per organisation, also for a search and a later page' do
      allow(People::Directory).to receive(:new).and_call_original

      list(query: 'a', page: 2)

      expect(People::Directory).to have_received(:new).twice
      expect(People::Directory).to have_received(:new).with(hash_including(organisation: north)).once
      expect(People::Directory).to have_received(:new).with(hash_including(organisation: south)).once
    end

    it 'runs the member read and the contact read once per organisation' do
      sql = statements { list(query: 'a') }

      # The visible memberships of the organisation: the member half of its directory.
      member_reads = sql.grep(/\ASELECT "memberships"\.\* FROM "memberships" WHERE "memberships"\."organisation_id"/)
      # The rows of those members, and the contacts: one statement each.
      people_reads = sql.grep(/\ASELECT "people"\.\* FROM "people"/)
      expect(member_reads.size).to eq(2)
      expect(people_reads.size).to eq(4)
      expect(people_reads.count { |statement| statement.include?('"people"."user_id" IS NULL') }).to eq(2)
      expect(sql.grep(/FROM "people"/).size).to eq(4)
    end

    it 'asks the same number of statements for 5 and for 50 people per organisation' do
      [north, south].each { |organisation| fill(organisation, 3) }
      few = statements { list }
      [north, south].each { |organisation| fill(organisation, 45) }
      many = statements { list }

      expect(few.grep(/FROM "people"/).size).to eq(4)
      expect(many.grep(/FROM "people"/).size).to eq(4)
      expect(many.size).to eq(few.size)
      expect(list.total).to eq(197)
    end

    # The same count again, read as a rule about members: the first page of the long list
    # shows more members than the whole short list, for the same number of statements.
    it 'asks no statement per member on the page' do
      [north, south].each { |organisation| fill(organisation, 2) }
      few_members = members_on_page(list)
      few = statements { list }
      [north, south].each { |organisation| fill(organisation, 20) }
      many_members = members_on_page(list)
      many = statements { list }

      expect([few_members, many_members]).to eq([6, 24])
      expect(many.size).to eq(few.size)
    end
  end

  # D11: the lead of a person's sources is the source with the most values on the card
  # (People::Lookup.value_count), on a tie the one with the newest last contact, then the
  # first in the order of the list. It is a value of its own: the order of the sources and
  # the name, kind and address of the row stay the first source's. Mara Mitglied: the
  # north has a row (department, phone) beside the account's email, the south none.
  describe 'the lead source' do
    let(:mara) { "#{north.id}:member:#{shared.id}" }

    def mara_row = row_named(list, 'Mara Mitglied')

    def mara_card = People::MergedCard.call(viewer: User.find(viewer.id), address: mara)

    it 'is the source with the most values, while the order, the name and the kind stay the first source\'s' do
      expect(mara_row.lead).to eq(north.id)

      person_in(south, user: shared, name: 'M. Mitglied', function: 'Beraterin', company: 'Suedwind AG',
                       department: 'Vertrieb', phone: '+49 40 5550100')
      row = mara_row

      expect(row.lead).to eq(south.id)
      expect(organisations_of(row)).to eq(['Nord GmbH', 'Sued AG'])
      expect([row.name, row.kind]).to eq(['Mara Mitglied', 'member'])
      expect(row.sources.map(&:value_count)).to eq([3, 5])
    end

    it 'goes to the newer last contact on equal counts' do
      person_in(south, user: shared, name: 'Mara Mitglied', function: 'Beraterin', company: 'Suedwind AG')
      expect(mara_row.sources.map(&:value_count)).to eq([3, 3])
      expect(mara_row.lead).to eq(north.id)

      Prosopite.pause do
        meeting_in(north, at: 20.days.ago, user: shared)
        meeting_in(south, at: 2.days.ago, user: shared)
      end

      expect(mara_row.lead).to eq(south.id)
      expect(mara_card.lead).to eq(south.id)
    end

    it 'goes to the first source in the order of the list on equal counts without a last contact' do
      person_in(south, user: shared, name: 'Mara Mitglied', function: 'Beraterin', company: 'Suedwind AG')

      expect(mara_row.lead).to eq(north.id)
      expect(mara_card.lead).to eq(north.id)
    end

    # The one rule, asked by the list and by the card: both name the same lead, also where
    # it is not the first source, and the card keeps its address.
    it 'is the same for a row and the card of its person, also when the lead is not the first source' do
      person_in(south, user: shared, name: 'M. Mitglied', function: 'Beraterin', company: 'Suedwind AG',
                       department: 'Vertrieb', phone: '+49 40 5550100')

      card = mara_card

      expect([mara_row.lead, card.lead]).to eq([south.id, south.id])
      expect(card.address).to eq(mara)
      expect(card.sources.map(&:organisation_name)).to eq(['Nord GmbH', 'Sued AG'])
    end

    # Review of #238: the count comes before the last contact. A swapped rank went unseen.
    it 'goes to the source with more values before the one with the newer last contact' do
      person_in(south, user: shared, name: 'M. Mitglied', function: 'Beraterin', company: 'Suedwind AG',
                       department: 'Vertrieb', phone: '+49 40 5550100')
      Prosopite.pause do
        meeting_in(north, at: 2.days.ago, user: shared)
        meeting_in(south, at: 30.days.ago, user: shared)
      end

      expect(mara_row.sources.map(&:value_count)).to eq([3, 5])
      expect([mara_row.lead, mara_card.lead]).to eq([south.id, south.id])
    end

    it 'names no lead for no sources' do
      expect(described_class.lead_of([])).to be_nil
    end
  end

  # The token door (GET /api/v1/people) reads with the reach of its token: an organisation
  # contributes only when the token reaches it with every project. The reach is applied
  # where the organisations are chosen, so rows, sources, merges, the filter, every number
  # and the card follow from it. Without a reach (the web page, the writes of a merge)
  # nothing changes.
  describe 'the reach of a token (reach:)' do
    def reach(by_organisation)
      PersonalAccessToken::Reach.new(project_ids_by_organisation: by_organisation)
    end

    def card_at(address, across:)
      People::MergedCard.call(viewer: User.find(viewer.id), address: address, across: across)
    end

    it 'reads every organisation without a reach, as before' do
      without, unnamed = Prosopite.pause { [list(reach: nil), list] }

      expect(names(without)).to eq(names(unnamed))
      expect(without.organisations.pluck(:name)).to eq(['Nord GmbH', 'Sued AG'])
    end

    it 'reads only the organisations the token reaches, and names no other' do
      result = list(reach: reach(north.id => nil))

      expect(names(result)).to eq(['Kai Kontakt', 'Mara Mitglied', 'Nora Nord', 'Vera Viewer'])
      expect(result.rows.flat_map { |row| organisations_of(row) }.uniq).to eq(['Nord GmbH'])
      expect([result.total, result.organisations]).to eq([4, [{ id: north.id, name: 'Nord GmbH' }]])
      expect(leaves(result).grep(String)).not_to include('Sued AG', south.id)
      expect(list(reach: reach(north.id => nil, south.id => nil)).organisations.pluck(:name)).to eq(['Nord GmbH', 'Sued AG'])
    end

    it 'leaves out an organisation the token reaches with some projects only' do
      project = ActsAsTenant.with_tenant(south) { create(:project, organisation: south) }

      result = list(reach: reach(north.id => nil, south.id => [project.id]))

      expect(result.organisations.pluck(:name)).to eq(['Nord GmbH'])
      expect(result.rows.flat_map { |row| organisations_of(row) }.uniq).to eq(['Nord GmbH'])
      expect(list(reach: reach(north.id => nil, south.id => nil)).organisations.pluck(:name)).to eq(['Nord GmbH', 'Sued AG'])
    end

    it 'loads only organisation records the token reaches with every project' do
      join_organisation(viewer, west, admin: true)
      token_reach = reach(north.id => nil, south.id => [SecureRandom.uuid])
      loaded = 0
      count = ->(*, payload) { loaded += payload[:record_count] if payload[:class_name] == 'Organisation' }

      result = ActiveSupport::Notifications.subscribed(count, 'instantiation.active_record') { list(reach: token_reach) }

      expect(result.organisations.pluck(:id)).to eq([north.id])
      expect(loaded).to eq(1)
    end

    # The same read with the reach of a real token: the owner an active member of three
    # organisations, the token naming the first with every project, the second with one
    # project and the third not at all. Read through the one scope of that question
    # (Organisation.reached_with_every_project), so only the first is loaded.
    it 'loads the one organisation a real token reaches with every project' do
      join_organisation(viewer, west, admin: true)
      project = ActsAsTenant.with_tenant(south) { create(:project, organisation: south) }
      token = create(:personal_access_token, user: viewer, organisations: [north, south], project_scopes: { south => [project] })
      result = nil

      loaded = organisation_ids_loaded { result = list(reach: token.reach) }

      expect(loaded).to eq([north.id])
      expect(result.organisations).to eq([{ id: north.id, name: 'Nord GmbH' }])
      expect(result.rows.flat_map { |row| organisations_of(row) }.uniq).to eq(['Nord GmbH'])
      # The counterpart: the web read of the same person loads all three.
      expect(organisation_ids_loaded { list }).to eq([north.id, south.id, west.id])
    end

    it 'loads no organisation at all for a reach that holds none with every project' do
      project = ActsAsTenant.with_tenant(south) { create(:project, organisation: south) }
      result = nil

      loaded = organisation_ids_loaded { result = list(reach: reach(south.id => [project.id])) }

      expect(loaded).to eq([])
      expect([result.rows, result.total, result.organisations]).to eq([[], 0, []])
    end

    # Every directory the read builds, not only the one it should: a read that builds the
    # directory of an organisation outside the reach and drops it afterwards answers the
    # same rows, and only this list shows it.
    it 'reads nothing of an organisation outside the reach' do
      read = []
      allow(People::Directory).to receive(:new).and_wrap_original do |original, **options|
        read << options.fetch(:organisation).id
        original.call(**options)
      end

      list(reach: reach(north.id => nil)).rows
      expect(read).to eq([north.id])

      read.clear
      list(reach: reach(north.id => nil, south.id => nil)).rows
      expect(read).to eq([north.id, south.id])
    end

    it 'still asks for the active membership and the people right inside the reach' do
      both = reach(north.id => nil, south.id => nil)
      take_people_right(viewer, south)
      expect(list(reach: both).organisations.pluck(:name)).to eq(['Nord GmbH'])

      Membership.find_by!(user: viewer, organisation: north).update!(active: false)
      expect(list(reach: both).organisations).to eq([])
    end

    it 'answers no row, no number and no organisation when the reach holds none of them' do
      result = list(reach: reach(west.id => nil))

      expect([result.rows, result.total, result.organisations, result.page, result.pages]).to eq([[], 0, [], 1, 1])
      expect(list(reach: reach(north.id => nil)).total).to eq(4)
    end

    it 'shows a merge over two organisations as one row with the source the token reaches' do
      group = create(:person_group, owner: viewer)
      create(:person_group_entry, person_group: group, organisation: north, person_id: north_contact.id)
      create(:person_group_entry, person_group: group, organisation: south, person_id: south_contact.id)
      expect(list.rows.select { |row| row.name == 'Kai Kontakt' }.map { |row| organisations_of(row) }).to eq([['Nord GmbH', 'Sued AG']])

      kai = list(reach: reach(north.id => nil)).rows.select { |row| row.name == 'Kai Kontakt' }

      expect(kai.map { |row| organisations_of(row) }).to eq([['Nord GmbH']])
      expect(kai.first.merge_id).to be_nil
    end

    it 'refuses an organisation filter outside the reach like an unknown one' do
      expect { list(reach: reach(north.id => nil), org: south.id) }.to raise_error(described_class::UnknownOrganisation)
      expect(list(reach: reach(north.id => nil), org: north.id).total).to eq(4)
    end

    it 'gives the card of the same read only the sources inside the reach' do
      north_mara = People::MergedCard.address_of(north.id, "member:#{shared.id}")
      south_mara = People::MergedCard.address_of(south.id, "member:#{shared.id}")
      narrow = -> { described_class.new(viewer: User.find(viewer.id), reach: reach(north.id => nil)) }

      expect(card_at(north_mara, across: narrow.call).sources.map(&:organisation_name)).to eq(['Nord GmbH'])
      expect(card_at(south_mara, across: narrow.call)).to be_nil
      expect(card_at(south_mara, across: nil).sources.map(&:organisation_name)).to eq(['Nord GmbH', 'Sued AG'])
    end
  end

  # The token door pages by the size its client asks for; the web keeps PER_PAGE.
  describe 'the size of a page (per_page:)' do
    before do
      Prosopite.pause do
        (1..12).each { |number| person_in(north, name: format('Anton Beispiel %02d', number)) }
      end
    end

    it 'cuts the page at the size asked for and counts the pages by it' do
      result = list(per_page: 5, page: 2)

      expect([result.total, result.page, result.pages, result.per_page]).to eq([17, 2, 4, 5])
      expect(names(result)).to eq((6..10).map { |number| format('Anton Beispiel %02d', number) })
    end

    it 'holds a page beyond the end at the last page of that size' do
      result = list(per_page: 5, page: 99)

      expect([result.page, names(result)]).to eq([4, ['Nora Nord', 'Vera Viewer']])
    end

    # The token door: a client pages until a page comes back empty, as at the door of one
    # organisation. Held at the last page, that loop never ended.
    it 'answers a page beyond the end with no rows and its own number without hold_last_page' do
      last = list(per_page: 5, page: 4, hold_last_page: false)
      beyond = list(per_page: 5, page: 5, hold_last_page: false)

      expect([last.page, names(last)]).to eq([4, ['Nora Nord', 'Vera Viewer']])
      expect([beyond.total, beyond.page, beyond.pages, beyond.rows]).to eq([17, 5, 4, []])
      expect(list(per_page: 5, page: 99, hold_last_page: false).rows).to eq([])
    end

    it 'answers the first page of an empty list with no rows without hold_last_page' do
      result = list(query: 'kein Treffer hier', page: 1, hold_last_page: false)

      expect([result.total, result.page, result.pages, result.rows]).to eq([0, 1, 1, []])
    end

    it 'keeps PER_PAGE without per_page, as before' do
      result = list

      expect([result.per_page, result.pages, result.rows.size]).to eq([described_class::PER_PAGE, 1, 17])
    end
  end
end
