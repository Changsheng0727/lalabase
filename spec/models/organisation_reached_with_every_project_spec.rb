# frozen_string_literal: true

require 'rails_helper'

# What: Organisation.reached_with_every_project, the scope that narrows a relation of
#   organisations to those a token's reach holds with every project
#   (PersonalAccessToken::Reach#organisation_ids_with_every_project).
# Why: a read that covers a whole organisation (the people directory, the conversations)
#   is open only to a token that reaches the organisation with every project. A caller
#   that loads every active organisation of the owner first and drops most of them in Ruby
#   answers the same and reads more than the token may cause. So the narrowing is one
#   scope, chained to whatever relation the caller has, and it stands in the statement.
RSpec.describe Organisation, '.reached_with_every_project', :ci_guard do
  let(:whole) { create(:organisation, name: 'Ahorn Beispiel GmbH', conversations_enabled: true) }
  let(:partly) { create(:organisation, name: 'Birke Muster AG', conversations_enabled: true) }
  let(:unnamed) { create(:organisation, name: 'Kiefer Probe KG', conversations_enabled: true) }
  let(:owner) { create(:user) }
  let(:project) { ActsAsTenant.with_tenant(partly) { create(:project, organisation: partly) } }

  # The owner is an active member of all three. The token names the first with every
  # project, the second with one project, and the third not at all.
  let!(:memberships) do
    Prosopite.pause do
      [whole, partly, unnamed].index_with do |organisation|
        ActsAsTenant.with_tenant(organisation) { create(:membership, user: owner, organisation: organisation, active: true) }
      end
    end
  end

  let(:token) do
    create(:personal_access_token, user: owner, organisations: [whole, partly], project_scopes: { partly => [project] })
  end

  def reach_of(by_organisation)
    PersonalAccessToken::Reach.new(project_ids_by_organisation: by_organisation)
  end

  it 'keeps the organisations the token reaches with every project, and no other' do
    expect(owner.active_organisations.reached_with_every_project(token.reach).by_name).to eq([whole])
    # The counterpart: without the scope the relation holds all three.
    expect(owner.active_organisations.by_name).to eq([whole, partly, unnamed])
  end

  it 'narrows in the statement: only the organisation of the reach is loaded' do
    reach = token.reach

    loaded = organisation_ids_loaded { owner.active_organisations.reached_with_every_project(reach).by_name.to_a }

    expect(loaded).to eq([whole.id])
  end

  it 'is a relation that takes further conditions and an order' do
    both = reach_of(whole.id => nil, unnamed.id => nil)
    relation = owner.active_organisations.reached_with_every_project(both)

    expect(relation).to be_a(ActiveRecord::Relation)
    expect(relation.by_name.pluck(:id)).to eq([whole.id, unnamed.id])
    expect(relation.where(name: 'Kiefer Probe KG').pluck(:id)).to eq([unnamed.id])
    expect([relation.count, relation.exists?(partly.id)]).to eq([2, false])
  end

  it 'keeps the conditions of the relation it is chained to' do
    both = reach_of(whole.id => nil, unnamed.id => nil)
    unnamed.update!(conversations_enabled: false)

    expect(owner.active_organisations.where(conversations_enabled: true).reached_with_every_project(both).pluck(:id))
      .to eq([whole.id])

    # A reach built by hand that still names an organisation its owner was deactivated
    # in: the membership rule of the relation holds beside the scope.
    memberships[whole].update!(active: false)
    expect(owner.active_organisations.reached_with_every_project(both).pluck(:id)).to eq([unnamed.id])
  end

  it 'follows the reach of the token when a membership is deactivated' do
    memberships[whole].update!(active: false)

    expect(owner.active_organisations.reached_with_every_project(token.reach)).to be_empty
    expect(described_class.reached_with_every_project(token.reach)).to be_empty
  end

  it 'is empty for a reach that holds no organisation with every project' do
    [reach_of({}), reach_of(partly.id => [project.id]), reach_of(partly.id => [])].each do |reach|
      relation = owner.active_organisations.reached_with_every_project(reach)

      expect(relation).to be_a(ActiveRecord::Relation)
      expect([relation.to_a, relation.by_name.count, relation.exists?]).to eq([[], 0, false])
    end
  end

  it 'has no form without a reach: nil is refused, never read as every organisation' do
    expect { owner.active_organisations.reached_with_every_project(nil) }.to raise_error(NoMethodError)
  end
end
