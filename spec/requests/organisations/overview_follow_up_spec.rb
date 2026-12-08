# frozen_string_literal: true

require 'rails_helper'

# The overview widget "Nachfassen" (Overview::FollowUp, Overview::FollowUpComponent), on the page:
# which tickets it lists (the ones I follow, as the bell says, open, with somebody else, silent
# for days), in which order, and what never reaches it: a ticket of a project the reader may not open,
# a ticket the reader muted, and the widget itself for a reader without the ticket area.
RSpec.describe 'Overview widget "Nachfassen"', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user, first_name: 'Rita', last_name: 'Leser') }
  let(:colleague) { create(:user, first_name: 'Ben', last_name: 'Kollege') }
  let(:third) { create(:user, first_name: 'Clara', last_name: 'Dritte') }
  let(:project) { new_project('Projekt Alpha') }
  let(:closed_project) { new_project('Projekt Geschlossen') }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause do
      make_token_owner_a_member(reader, organisation, projects: [project])
      make_token_owner_a_member(colleague, organisation, projects: [project, closed_project])
      make_token_owner_a_member(third, organisation, projects: [project])
      store_widget
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def new_project(name)
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: name) }
  end

  # The widget alone on the page.
  def store_widget(limit: nil)
    OverviewConfiguration.where(user: reader, organisation: organisation).delete_all
    widget = { 'key' => 'follow_up', 'limit' => limit }.compact
    create(:overview_configuration, user: reader, organisation: organisation, layout: [{ 'widgets' => [widget] }])
  end

  # A ticket of the reader that lies with the colleague and was last touched `silent` ago, unless
  # an example says otherwise.
  def ticket(title, by: reader, with: [colleague], silent: 6.days, in_project: project, status: nil)
    Prosopite.pause do
      created = create(:ticket, project: in_project, organisation: organisation, creator: by, title: title)
      Array(with).each { |person| created.assignees << person }
      attributes = status ? created.custom_attributes.merge('status' => status) : created.custom_attributes
      created.update_columns(updated_at: silent.ago, custom_attributes: attributes)
      created
    end
  end

  def subscription(of:, mode:, user: reader)
    Prosopite.pause do
      NotificationSubscription.find_or_initialize_by(user: user, subscribable: of)
                              .update!(mode: mode, organisation: organisation)
    end
  end

  def status_values(in_project, done: [], backlog: [])
    Prosopite.pause do
      options = done.map { |value| { 'value' => value, 'system_functions' => ['is_closed'] } } +
                backlog.map { |value| { 'value' => value, 'system_functions' => ['is_backlog'] } }
      create(:ticket_attribute_definition, :select, project: in_project, name: 'status',
                                                    options: { 'allowed_values' => options })
    end
  end

  def page
    sign_in reader
    get organisation_root_path(organisation)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def widget
    page.at_css('[data-overview-follow-up]') || raise('no widget on the page')
  end

  def titles(of = widget)
    of.css('[data-follow-up-ticket] a > span:first-child').map { |node| node.text.strip }
  end

  def empty_line
    I18n.t('overview.follow_up.empty')
  end

  describe 'a ticket to follow up' do
    it 'is one I created that lies silent with somebody else: who has it, where, for how long' do
      mine = ticket('Angebot nachfassen', silent: 6.days + 2.hours)

      row = widget.at_css("[data-follow-up-ticket='#{mine.id}']")

      expect(row.at_css('a')['href']).to eq(organisation_project_ticket_path(organisation, project, mine))
      expect(row.text.squish).to eq(
        "Angebot nachfassen #{colleague.display_name} · Projekt Alpha #{I18n.t('overview.follow_up.silent_days', count: 6)}"
      )
    end

    it 'is not one I created and no longer follow' do
      mine = ticket('Erstellt, folge nicht mehr')
      Prosopite.pause { NotificationSubscription.where(user: reader, subscribable: mine).delete_all }

      expect(widget.text).to include(empty_line)
    end

    # The bell of such a ticket says "not following" and switching it off deletes the row: no
    # mute could ever take the ticket off the list.
    it 'is not one I created when I do not follow what I create and do not follow it' do
      Prosopite.pause { reader.notification_settings.update('auto_follow_created' => false) }
      ticket('Erstellt, ohne zu folgen')

      expect(widget.text).to include(empty_line)
    end

    # The codebase import names the person who ran it as creator and subscribes nobody; the bell
    # of such a ticket says "not following".
    it 'is not one I created without ever following it, as an import makes it' do
      Prosopite.pause do
        imported = build(:ticket, project: project, organisation: organisation, creator: reader, title: 'Importiert')
        imported.skip_auto_subscribe = true
        imported.save!
        imported.assignees << colleague
        imported.update_columns(updated_at: 30.days.ago)
        NotificationSubscription.where(user: reader, subscribable: imported).delete_all
      end

      expect(widget.text).to include(empty_line)
    end

    it 'is one I created and follow by hand when I do not follow what I create' do
      Prosopite.pause { reader.notification_settings.update('auto_follow_created' => false) }
      mine = ticket('Erstellt, von Hand gefolgt')
      subscription(of: mine, mode: 'follow')

      expect(titles).to eq(['Erstellt, von Hand gefolgt'])
    end

    it 'is also one somebody else created that I follow' do
      followed = ticket('Von der Kollegin, ich folge', by: colleague, with: [third])
      subscription(of: followed, mode: 'follow')
      ticket('Von der Kollegin, geht mich nichts an', by: colleague, with: [third])

      expect(titles).to eq(['Von der Kollegin, ich folge'])
    end

    it 'names everybody who has it' do
      ticket('Bei zweien', with: [third, colleague])

      expect(widget.text.squish).to include("#{[colleague, third].map(&:display_name).to_sentence} · Projekt Alpha")
    end

    # A deleted account keeps its assignment rows, and the ticket shows nobody who has it.
    it 'is not one that lies only with an account that was deleted' do
      ticket('Bei einem gelöschten Konto', with: [third])
      Prosopite.pause { third.soft_delete_and_anonymize! }

      expect(widget.text).to include(empty_line)
    end

    it 'names only the people who still have an account' do
      ticket('Bei zweien, eine gelöscht', with: [third, colleague])
      Prosopite.pause { third.soft_delete_and_anonymize! }

      expect(widget.text.squish).to include("#{colleague.display_name} · Projekt Alpha")
    end

    it 'counts as silent from the fifth day on, by the hour' do
      ticket('Genau fünf Tage', silent: 5.days + 1.minute)
      ticket('Noch nicht ganz', silent: 5.days - 5.minutes)

      expect(titles).to eq(['Genau fünf Tage'])
    end
  end

  describe 'a ticket that is not listed' do
    it 'is one that somebody touched in the last days' do
      ticket('Gestern kommentiert', silent: 1.day)

      expect(widget.text).to include(empty_line)
    end

    it 'is one that lies with me, alone or with others' do
      ticket('Liegt bei mir', with: [reader])
      ticket('Liegt bei uns beiden', with: [reader, colleague])

      expect(widget.text).to include(empty_line)
    end

    it 'is one that lies with nobody' do
      ticket('Niemand zugewiesen', with: [])

      expect(widget.text).to include(empty_line)
    end

    it 'is one that is done or parked, by the status values of its own project' do
      other = new_project('Projekt Beta')
      Prosopite.pause do
        make_token_owner_a_member(reader, organisation, projects: [other])
        make_token_owner_a_member(colleague, organisation, projects: [other])
      end
      status_values(project, done: ['erledigt'], backlog: ['später'])
      # "erledigt" means nothing in the other project: there the ticket is open.
      status_values(other, done: ['abgenommen'])
      ticket('Hier erledigt', status: 'erledigt')
      ticket('Hier zurückgestellt', status: 'später')
      ticket('Dort noch offen', status: 'erledigt', in_project: other)

      expect(titles).to eq(['Dort noch offen'])
    end

    it 'is one I muted, although I created it' do
      muted = ticket('Stummgeschaltet')
      subscription(of: muted, mode: 'mute')
      ticket('Nicht stumm')

      expect(titles).to eq(['Nicht stumm'])
    end

    it 'is one that only somebody else follows' do
      foreign = ticket('Folgt nur die Dritte', by: colleague, with: [colleague])
      subscription(of: foreign, mode: 'follow', user: third)

      expect(widget.text).to include(empty_line)
    end

    it 'is one in a project I may not open, even one I created' do
      ticket('Im geschlossenen Projekt', in_project: closed_project)

      text = widget.text

      expect(text).to include(empty_line)
      expect(text).not_to include('Im geschlossenen Projekt', 'Projekt Geschlossen')
    end

    it 'is one in an archived project' do
      archived = new_project('Projekt Archiv')
      Prosopite.pause do
        make_token_owner_a_member(reader, organisation, projects: [archived])
        make_token_owner_a_member(colleague, organisation, projects: [archived])
      end
      ticket('Im archivierten Projekt', in_project: archived)
      ticket('Im laufenden Projekt')
      Prosopite.pause { archived.update_columns(archived_at: Time.current) }

      expect(titles).to eq(['Im laufenden Projekt'])
    end
  end

  describe 'the list' do
    it 'starts with the ticket that was silent longest' do
      ticket('Seit sechs Tagen', silent: 6.days)
      ticket('Seit drei Wochen', silent: 21.days)
      ticket('Seit neun Tagen', silent: 9.days)

      expect(titles).to eq(['Seit drei Wochen', 'Seit neun Tagen', 'Seit sechs Tagen'])
    end

    it 'is cut at the limit and says in words how many more there are' do
      7.times { |index| ticket("Still #{index}", silent: (6 + index).days) }

      shown = widget

      expect(titles(shown).size).to eq(Dashboards::LayoutEngine::DEFAULT_ITEM_LIMIT)
      expect(titles(shown).first).to eq('Still 6')
      expect(shown.at_css('[data-follow-up-more]').text.strip).to eq(I18n.t('overview.follow_up.more', count: 2))
    end

    it 'follows the limit set in the editor, and says nothing more when everything is shown' do
      Prosopite.pause { store_widget(limit: 10) }
      7.times { |index| ticket("Still #{index}", silent: (6 + index).days) }

      shown = widget

      expect(titles(shown).size).to eq(7)
      expect(shown.at_css('[data-follow-up-more]')).to be_nil
    end

    it 'is one quiet line for a person with nothing to follow up' do
      expect(widget.text.squish).to eq("#{I18n.t('overview.widgets.follow_up')} #{empty_line}")
    end
  end

  describe 'a reader without the ticket area' do
    it 'gets no list, and no ticket of the project' do
      Prosopite.pause do
        ProjectPermission.find_by!(user: reader, project: project).update!(tickets_access: 'no_access', notes_access: 'read_only')
      end
      ticket('Nicht für mich')

      shown = page

      expect(shown.at_css('[data-overview-follow-up]')).to be_nil
      expect(shown.text).not_to include('Nicht für mich')
    end
  end

  describe 'the queries' do
    def statements
      sign_in reader
      capture_sql { get organisation_root_path(organisation) }.size
    end

    it 'are as many for ten tickets as for one' do
      Prosopite.pause { store_widget(limit: 10) }
      ticket('Eins')
      statements # the first page of a session asks more than the ones after it
      few = statements

      9.times { |index| ticket("Still #{index}", with: [colleague, third]) }

      expect(statements).to eq(few)
    end
  end
end
