# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::AcrossOrganisations, the read of the page "all messages" above the
#       organisations (GET /conversations): the conversations of a person as ONE list, across
#       the organisations in which conversations are on.
# Why:  that page has no organisation, and a conversation is read through its rule alone
#       (Conversation.visible_to), inside the tenant. Pinned: a row only for a conversation
#       the person reads now, in an organisation that is on; the newest post first, whatever
#       organisation it is in; a page cut after the merge; `org` narrows and names nothing
#       else; every read of a conversation under the tenant of its organisation, and none
#       left behind for the view: a row is plain values and accounts, no conversation.
RSpec.describe Conversations::AcrossOrganisations, :ci_guard do
  let(:user) { create(:user) }
  let(:colleague) { create(:user) }
  let(:north) { create(:organisation, :conversations_enabled, name: 'Nordwind GmbH') }
  let(:south) { create(:organisation, :conversations_enabled, name: 'Suedhang AG') }
  # A member here as well, but conversations are off: it contributes nothing.
  let(:quiet) { create(:organisation, name: 'Mittelweg KG') }

  before do
    switch_conversations(on: false)
    Prosopite.pause do
      [north, south, quiet].each do |organisation|
        ActsAsTenant.with_tenant(organisation) { create(:membership, user: user, organisation: organisation, active: true) }
      end
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  # A conversation the recipient takes part in, with one unread message of the author,
  # its newest post `ago` in the past.
  def conversation_in(organisation, title:, ago: 1.hour, recipient: user, author: colleague)
    Prosopite.pause do
      conversation = conversation_notification_row(organisation: organisation, recipient: recipient, author: author, title: title).last
      ActsAsTenant.with_tenant(organisation) { conversation.update!(last_post_at: ago.ago) }
      conversation
    end
  end

  def read(**)
    described_class.call(user: user, per_page: 20, **)
  end

  def titles(result)
    result.rows.map(&:title)
  end

  it 'lists the conversations of every organisation that is on, the newest post first' do
    conversation_in(north, title: 'Nord, alt', ago: 3.hours)
    conversation_in(south, title: 'Sued, neu', ago: 1.hour)
    conversation_in(north, title: 'Nord, mittel', ago: 2.hours)
    conversation_in(quiet, title: 'Aus')

    result = read

    expect(titles(result)).to eq(['Sued, neu', 'Nord, mittel', 'Nord, alt'])
    expect(result.rows.map { |row| row.organisation.name }).to eq(['Suedhang AG', 'Nordwind GmbH', 'Nordwind GmbH'])
    expect(result.organisations).to eq([{ id: north.id, name: 'Nordwind GmbH' }, { id: south.id, name: 'Suedhang AG' }])
    expect(result.page.count).to eq(3)
  end

  it 'lists an organisation that was switched on, and every active one under the instance switch' do
    conversation_in(quiet, title: 'Aus')
    expect(titles(read)).to eq([])

    switch_conversations(on: true)

    expect(titles(read)).to eq(['Aus'])
    expect(read.organisations.pluck(:name)).to eq(['Mittelweg KG', 'Nordwind GmbH', 'Suedhang AG'])
  end

  it 'has no row for a conversation the person does not read now' do
    own = conversation_in(north, title: 'Meine')
    conversation_in(north, title: 'Fremde', recipient: colleague)
    left = conversation_in(south, title: 'Verlassen')
    expect(titles(read)).to contain_exactly('Meine', 'Verlassen')

    ActsAsTenant.with_tenant(south) do
      ConversationParticipant.where(conversation_id: left.id, user_id: user.id).delete_all
    end
    expect(titles(read)).to eq(['Meine'])

    Membership.find_by(user: user, organisation: north).update!(active: false)
    result = read
    expect(titles(result)).to eq([])
    # A deactivated membership is no organisation of the list either.
    expect(result.organisations.pluck(:id)).to eq([south.id])

    Membership.find_by(user: user, organisation: north).update!(active: true)
    expect(titles(read)).to eq([own.title])
  end

  it 'answers nobody with an empty list' do
    conversation_in(north, title: 'Meine')

    result = described_class.call(user: nil, per_page: 20)

    expect(result.rows).to eq([])
    expect(result.organisations).to eq([])
    expect(result.page.count).to eq(0)
  end

  # The archive is the person's own: "Alle" of the page leaves an archived
  # conversation out, "Archiviert" lists it alone, and a read that names
  # neither (the token door) lists both, as before the archive existed.
  describe 'archived:' do
    it 'lists the archive alone, everything but it, or both when it names neither' do
      conversation_in(north, title: 'Behalten', ago: 1.hour)
      shelved = conversation_in(south, title: 'Abgelegt', ago: 2.hours)
      ActsAsTenant.with_tenant(south) do
        result = Actors::ArchiveConversation.call(conversation: shelved, current_user: user, archived: true)
        raise result.errors.to_s unless result.success?
      end

      expect(titles(read(archived: false))).to eq(['Behalten'])
      expect(titles(read(archived: true))).to eq(['Abgelegt'])
      expect(titles(read)).to eq(%w[Behalten Abgelegt])
      # The select keeps naming every organisation of the list.
      expect(read(archived: true).organisations.pluck(:id)).to eq([north.id, south.id])
    end
  end

  describe 'org' do
    before do
      conversation_in(north, title: 'Nord')
      conversation_in(south, title: 'Sued')
    end

    it 'narrows the list to one organisation and keeps naming all of them' do
      result = read(org: south.id)

      expect(titles(result)).to eq(['Sued'])
      expect(result.page.count).to eq(1)
      expect(result.organisations.pluck(:id)).to eq([north.id, south.id])
      expect(titles(read(org: south.id.upcase))).to eq(['Sued'])
    end

    it 'is no filter when empty' do
      expect(titles(read(org: ''))).to contain_exactly('Nord', 'Sued')
      expect(titles(read(org: nil))).to contain_exactly('Nord', 'Sued')
    end

    it 'refuses everything that names no organisation of the list, with one error' do
      foreign = create(:organisation, :conversations_enabled, name: 'Fremd AG')
      left = create(:organisation, :conversations_enabled, name: 'Ehemals GmbH')
      Prosopite.pause do
        ActsAsTenant.with_tenant(left) { create(:membership, user: user, organisation: left, active: false) }
      end
      expect(titles(read(org: north.id))).to eq(['Nord'])

      # The loop is the example's: one read per value.
      Prosopite.pause do
        [foreign.id, left.id, quiet.id, SecureRandom.uuid, 'not-an-id', [north.id], { id: north.id }, 7].each do |org|
          expect { read(org: org) }.to raise_error(described_class::UnknownOrganisation), org.inspect
        end
      end
    end
  end

  describe 'what a row says' do
    it 'counts the unread messages of the person and names the newest message' do
      unread = conversation_in(north, title: 'Ungelesen', ago: 1.hour)
      conversation_in(south, title: 'Gelesen', ago: 2.hours)
      ActsAsTenant.with_tenant(north) do
        Notification.where(notifiable: unread, recipient: user).update_all(group_count: 3)
      end
      ActsAsTenant.with_tenant(south) do
        Notification.where(recipient: user).update_all(state: 'read', read_at: Time.current)
      end

      first, second = read.rows

      expect(first.unread).to eq(3)
      expect(first.last_message.text).to eq('Guten Morgen, hier ist der Stand.')
      expect(first.last_message.author).to eq(colleague)
      expect(first.last_message.own).to be(false)
      expect(second.unread).to eq(0)
      expect(second.last_message.text).to eq('Guten Morgen, hier ist der Stand.')
    end

    it 'counts no row of somebody else' do
      shared = conversation_in(north, title: 'Geteilt', recipient: colleague, author: user)
      Prosopite.pause { ActsAsTenant.with_tenant(north) { expect(shared.visible_to?(user)).to be(true) } }

      row = read.rows.sole

      # The unread row is the colleague's: the author has none.
      expect(row.unread).to eq(0)
      expect(row.last_message.own).to be(true)
    end

    it 'hands out plain values and accounts, which a view reads without a tenant' do
      north_one = conversation_in(north, title: 'Nord')
      conversation_in(south, title: 'Sued', ago: 2.hours)

      rows = read.rows

      expect(ActsAsTenant.current_tenant).to be_nil
      read_by_a_view = lambda do
        rows.map { |row| [row.id, row.to_param, row.title, row.last_post_at, row.organisation.name, row.people.map(&:email)] }
      end
      expect(count_queries(&read_by_a_view)).to eq(0)
      expect(rows.first).to have_attributes(id: north_one.id, to_param: north_one.id, title: 'Nord')
      expect(rows.first.last_post_at).to be_within(1.second).of(1.hour.ago)
      expect(rows.map { |row| row.people.map(&:id) }).to all(contain_exactly(user.id, colleague.id))
      expect(rows.flat_map(&:people)).to all(be_a(User))
      expect(rows.flat_map(&:to_h).flat_map(&:values)).not_to include(a_kind_of(Conversation))
    end
  end

  describe 'paging' do
    before do
      # Five conversations, alternating between the organisations by age.
      [[north, 'A', 1], [south, 'B', 2], [north, 'C', 3], [south, 'D', 4], [north, 'E', 5]].each do |organisation, title, hours|
        conversation_in(organisation, title: title, ago: hours.hours)
      end
    end

    def page(number, **)
      described_class.call(user: user, per_page: 2, page: number, **)
    end

    it 'cuts the page after the merge' do
      expect(titles(page(1))).to eq(%w[A B])
      expect(titles(page(2))).to eq(%w[C D])
      expect(titles(page(3))).to eq(%w[E])
      expect(page(2).page).to have_attributes(count: 5, page: 2, pages: 3, limit: 2)
    end

    it 'answers the first page for what names none, and the last one past the end' do
      # The loop is the example's: one read per value.
      Prosopite.pause do
        [nil, '', 'abc', '0', '-3', ['2'], { a: 1 }].each do |number|
          expect(titles(page(number))).to eq(%w[A B]), number.inspect
        end
      end
      expect(titles(page(99))).to eq(%w[E])
      expect(page('99').page.page).to eq(3)
    end

    it 'pages inside the organisation `org` names' do
      expect(titles(page(1, org: north.id))).to eq(%w[A C])
      expect(titles(page(2, org: north.id))).to eq(%w[E])
      expect(page(2, org: north.id).page).to have_attributes(count: 3, pages: 2)
    end

    it 'orders two conversations of one instant by id, the same way on every page' do
      at = 10.minutes.ago.change(usec: 0)
      twins = [north, south, north].map { |organisation| conversation_in(organisation, title: 'Zwilling') }
      twins.each { |twin| ActsAsTenant.with_tenant(twin.organisation) { twin.update_columns(last_post_at: at) } }

      listed = Prosopite.pause { [page(1), page(2)].flat_map { |result| result.rows.map(&:id) } }.first(3)

      expect(listed).to eq(twins.map(&:id).sort.reverse)
    end
  end

  describe 'the tenant' do
    it 'reads every conversation table under the tenant of its organisation and lifts it nowhere' do
      conversation_in(north, title: 'Nord')
      conversation_in(south, title: 'Sued')
      tenants = []
      sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        next unless payload[:sql].match?(/"conversations"|"conversation_posts"|"conversation_participants"|"notifications"/)

        tenants << ActsAsTenant.current_tenant
      end

      expect(titles(read)).to contain_exactly('Nord', 'Sued')

      expect(tenants).not_to be_empty
      expect(tenants.uniq).to contain_exactly(north, south)
      expect(ActsAsTenant.current_tenant).to be_nil
    ensure
      ActiveSupport::Notifications.unsubscribe(sub)
    end

    it 'reads nothing in an organisation that is off' do
      conversation_in(quiet, title: 'Aus')
      tenants = []
      sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        tenants << ActsAsTenant.current_tenant if payload[:sql].include?('"conversations"')
      end

      read

      expect(tenants).not_to include(quiet)
    ensure
      ActiveSupport::Notifications.unsubscribe(sub)
    end

    it 'reads no more statements for more rows of an organisation' do
      conversation_in(north, title: 'Eins')
      conversation_in(south, title: 'Zwei')
      read # what the first read of a process loads once is not counted
      few = count_queries { read }

      3.times { |index| conversation_in(north, title: "Mehr #{index}") }

      expect(count_queries { read }).to eq(few)
    end
  end

  # A token client reads the same list (Api::V1::ConversationsController): only the
  # organisations its token reaches with every project, narrowed in the statement that
  # finds the organisations, so no other one is loaded or searched.
  describe 'the reach of a token (reach:)' do
    let(:project) { ActsAsTenant.with_tenant(south) { create(:project, organisation: south) } }

    def reach(by_organisation)
      PersonalAccessToken::Reach.new(project_ids_by_organisation: by_organisation)
    end

    # What the read loaded and searched beside what it answered.
    def observed(**)
      result = loaded = nil
      searched = organisation_ids_searched_for_conversations { loaded = organisation_ids_loaded { result = read(**) } }
      [result, loaded, searched]
    end

    # Conversations are on in all three, and the person reads one in each.
    before do
      quiet.update!(conversations_enabled: true)
      conversation_in(north, title: 'Nord', ago: 3.hours)
      conversation_in(south, title: 'Sued', ago: 2.hours)
      conversation_in(quiet, title: 'Mitte', ago: 1.hour)
    end

    it 'reads every organisation that is on without a reach, as before' do
      without, unnamed = Prosopite.pause { [read(reach: nil), read] }

      expect(titles(without)).to eq(%w[Mitte Sued Nord])
      expect(titles(unnamed)).to eq(%w[Mitte Sued Nord])
      expect(without.organisations.pluck(:name)).to eq(['Mittelweg KG', 'Nordwind GmbH', 'Suedhang AG'])
    end

    # The owner an active member of three organisations; the token names the first with
    # every project, the second with one project and the third not at all.
    it 'reads the one organisation a token reaches with every project, and loads and searches no other' do
      token = create(:personal_access_token, user: user, organisations: [north, south], project_scopes: { south => [project] })
      token_reach = token.reach

      result, loaded, searched = observed(reach: token_reach)

      expect(titles(result)).to eq(['Nord'])
      expect([result.page.count, result.organisations]).to eq([1, [{ id: north.id, name: 'Nordwind GmbH' }]])
      expect(result.rows.map(&:organisation)).to eq([north])
      expect([loaded, searched]).to eq([[north.id], [north.id]])
      # The counterpart: the same person without a token is read in all three.
      expect(observed.last).to contain_exactly(north.id, south.id, quiet.id)
    end

    it 'answers an organisation outside that reach as one it does not know, and reads nothing for it' do
      token_reach = reach(north.id => nil, south.id => [project.id])

      # Two reads in a row, one per organisation that is asked for: no N+1.
      Prosopite.pause do
        [south.id, quiet.id].each do |id|
          loaded = nil
          searched = organisation_ids_searched_for_conversations do
            loaded = organisation_ids_loaded do
              expect { read(reach: token_reach, org: id) }.to raise_error(described_class::UnknownOrganisation)
            end
          end
          expect([loaded, searched]).to eq([[north.id], []]), id
        end
        expect(titles(read(reach: token_reach, org: north.id))).to eq(['Nord'])
      end
    end

    it 'keeps the order, the page and the unread count of the whole list' do
      conversation_in(north, title: 'Nord neu', ago: 1.minute)
      both = reach(north.id => nil, quiet.id => nil)
      whole = Prosopite.pause { read.rows.reject { |row| row.organisation == south } }

      narrowed = read(reach: both)

      expect(titles(narrowed)).to eq(['Nord neu', 'Mitte', 'Nord'])
      expect(narrowed.rows.map { |row| [row.id, row.unread, row.last_message&.text] })
        .to eq(whole.map { |row| [row.id, row.unread, row.last_message&.text] })
      expect(narrowed.page.count).to eq(3)
      expect(titles(described_class.call(user: user, per_page: 2, page: 2, reach: both))).to eq(['Nord'])
    end

    it 'still asks the switch and the active membership inside the reach' do
      all_three = reach(north.id => nil, south.id => nil, quiet.id => nil)
      expect(read(reach: all_three).organisations.pluck(:name)).to eq(['Mittelweg KG', 'Nordwind GmbH', 'Suedhang AG'])

      quiet.update!(conversations_enabled: false)
      expect(titles(read(reach: all_three))).to eq(%w[Sued Nord])

      # A reach built by hand keeps naming an organisation its owner was deactivated in.
      Membership.find_by!(user: user, organisation: north).update!(active: false)
      result, loaded, searched = observed(reach: all_three)

      expect([titles(result), loaded, searched]).to eq([['Sued'], [south.id], [south.id]])
    end

    it 'answers no row and no organisation, and reads nothing, for a reach that holds none with every project' do
      [reach({}), reach(south.id => [project.id])].each do |nothing|
        result, loaded, searched = observed(reach: nothing)

        expect([result.rows, result.organisations, result.page.count]).to eq([[], [], 0])
        expect([loaded, searched]).to eq([[], []])
      end
    end
  end

  def count_queries
    count = 0
    sub = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached]
    end
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end
end
