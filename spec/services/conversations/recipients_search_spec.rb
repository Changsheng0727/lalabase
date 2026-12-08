# frozen_string_literal: true

require 'rails_helper'

# What:  the search of Conversations::Recipients, the optional argument search:
#        (API 1.20 conversations.recipients): a part of the first and last name,
#        in any case, among the people somebody may write to.
# Why:   a client finds the person to write to by typing a part of the name. The
#        search narrows the people of the form and never widens them: an external
#        member of one project must not find a member of another project by name.
#        Without the argument nothing changes: the web form asks without one.
RSpec.describe Conversations::Recipients, :ci_guard, type: :service do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:shared) { create(:project, organisation: organisation) }
  let(:elsewhere) { create(:project, organisation: organisation) }

  let(:admin) { person('Ada', 'Admin', admin_role) }
  # Two people of the same project, one of another project, one of none.
  let(:colleague) { person('Carla', 'Kollegin', member_role, projects: [shared]) }
  let(:teammate) { person('Tom', 'Teamkarl', member_role, projects: [shared]) }
  let(:stranger) { person('Karl', 'Fremd', member_role, projects: [elsewhere]) }
  let(:customer) { person('Kim', 'Kunde', member_role) }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause { [admin, colleague, teammate, stranger, customer] }
  end

  after { ActsAsTenant.current_tenant = nil }

  def person(first_name, last_name, role, projects: [])
    user = create(:user, first_name: first_name, last_name: last_name)
    create(:membership, user: user, organisation: organisation, role: role, active: true)
    projects.each { |project| create(:project_permission, user: user, project: project, tickets_access: 'read_only') }
    user
  end

  def found(user, search)
    Prosopite.pause do
      described_class.for(user: user, organisation: organisation, search: search)
                     .order(:first_name, :last_name, :id).pluck(:id)
    end
  end

  # The list as the web form orders it (Organisations::ConversationsController#prepare_form).
  def form_list(user)
    Prosopite.pause do
      described_class.for(user: user, organisation: organisation).order(:first_name, :last_name, :id).map(&:display_name)
    end
  end

  it 'finds a part of the first or the last name, in any case' do
    expect(found(admin, 'KARL')).to eq([stranger.id, teammate.id])
    expect(found(admin, 'kArL')).to eq([stranger.id, teammate.id])
    expect(found(admin, 'eamkar')).to eq([teammate.id])
    expect(found(admin, 'carla kol')).to eq([colleague.id])
    expect(found(admin, 'zebra')).to eq([])
  end

  it 'narrows the people somebody may write to and never widens them' do
    expect(found(colleague, 'karl')).to eq([teammate.id])
    expect(found(colleague, 'fremd')).to eq([])
    expect(found(customer, 'karl')).to eq([])
    # The counterpart: the account admin is found by everybody, the other project's member by the admin.
    expect(found(customer, 'ada')).to eq([admin.id])
    expect(found(admin, 'fremd')).to eq([stranger.id])
  end

  it 'never finds the person themselves' do
    expect(found(admin, 'ada')).to eq([])
    expect(found(colleague, 'carla')).to eq([])
    # The counterpart: somebody else finds them.
    expect(found(teammate, 'carla')).to eq([colleague.id])
  end

  it 'takes % and _ as the characters they are, not as patterns' do
    underscore = Prosopite.pause { person('Lina_Ost', 'Beispiel', member_role, projects: [shared]) }

    expect(found(admin, '%')).to eq([])
    expect(found(admin, '_')).to eq([underscore.id])
    expect(found(admin, 'a_o')).to eq([underscore.id])
  end

  it 'is no search when it is blank: the people of the form' do
    everybody = found(admin, nil)

    expect(everybody.size).to eq(4)
    expect(found(admin, '')).to eq(everybody)
    expect(found(admin, '   ')).to eq(everybody)
  end

  it 'leaves the list of the web form as it is without the argument: the same people in the same order' do
    expect(form_list(admin)).to eq(['Carla Kollegin', 'Karl Fremd', 'Kim Kunde', 'Tom Teamkarl'])
    expect(form_list(colleague)).to eq(['Ada Admin', 'Tom Teamkarl'])
    expect(form_list(customer)).to eq(['Ada Admin'])

    statement = ->(**search) { Prosopite.pause { described_class.for(user: colleague, organisation: organisation, **search).to_sql } }
    expect(statement.call(search: nil)).to eq(statement.call)
  end
end
