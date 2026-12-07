# frozen_string_literal: true

require 'rails_helper'

# The guest role (P8 of the conversations plan): one per organisation, made on
# first use, never billable, never the default, and its name stays.
RSpec.describe Role, 'the guest role', type: :model do
  let(:organisation) { create(:organisation) }

  before { ActsAsTenant.current_tenant = organisation }

  describe '.guest_for' do
    it 'makes the role on first use: not billable, no right, not the default' do
      expect { described_class.guest_for(organisation) }.to change(described_class, :count).by(1)

      role = described_class.guest_for(organisation)
      expect(role).to have_attributes(title: Role::GUEST_TITLE, billable: false, is_default: false,
                                      organisation_id: organisation.id)
      expect(role.permissions).to be_empty
      expect(role).to be_guest
      expect(role).to be_grantable_by_invitation
    end

    it 'gives the same role every time' do
      first = described_class.guest_for(organisation)

      expect { described_class.guest_for(organisation) }.not_to change(described_class, :count)
      expect(described_class.guest_for(organisation)).to eq(first)
    end

    it 'gives each organisation its own' do
      other = create(:organisation)

      ours = described_class.guest_for(organisation)
      theirs = described_class.guest_for(other)

      expect(theirs).not_to eq(ours)
      expect(theirs.organisation_id).to eq(other.id)
    end

    it 'does not adopt a non-billable custom role with existing rights' do
      custom = create(:role, organisation: organisation, billable: false)
      custom.permissions.create!(category: 'people', action: 'manage_people', allowed: true)
      custom.update_column(:title, Role::GUEST_TITLE)

      expect { described_class.guest_for(organisation) }.to raise_error(Role::GuestTitleTaken)
      custom.update!(title: 'Directory managers')
      expect(described_class.guest_for(organisation).permissions).to be_empty
      expect(custom.permissions.first).to be_allowed
    end

    it 'refuses a billable role that holds the reserved name from before' do
      taken = create(:role, organisation: organisation, title: 'Kunde')
      taken.update_column(:title, Role::GUEST_TITLE)

      expect { described_class.guest_for(organisation) }.to raise_error(Role::GuestTitleTaken)
    end
  end

  describe 'what stays fixed' do
    let(:guest) { described_class.guest_for(organisation) }

    it 'keeps its name' do
      expect(guest.update(title: 'Kunden')).to be(false)
      expect(guest.errors.details[:title]).to include(error: :guest_title_fixed)
      expect(guest.reload.title).to eq(Role::GUEST_TITLE)
    end

    it 'stays outside the bill' do
      expect(guest.update(billable: true)).to be(false)
      expect(guest.errors.details[:base]).to include(error: :guest_role_billable)
    end

    it 'is never the default role' do
      expect(guest.update(is_default: true)).to be(false)
      expect(guest.errors.details[:base]).to include(error: :guest_role_not_default)
    end

    it 'takes a description like any role' do
      expect(guest.update(description: 'Kundinnen und Kunden')).to be(true)
    end
  end

  describe 'the reserved name' do
    it 'is refused for a new billable role' do
      role = build(:role, organisation: organisation, title: Role::GUEST_TITLE)

      expect(role).not_to be_valid
      expect(role.errors.details[:title]).to include(error: :reserved_for_guests)
    end

    it 'refuses the reserved title when renaming a non-billable default role' do
      role = create(:role, organisation: organisation, billable: false, is_default: true)

      expect(role.update(title: Role::GUEST_TITLE)).to be(false)
    end

    it 'is refused when a billable role is renamed to it' do
      role = create(:role, organisation: organisation, title: 'Kunde')

      expect(role.update(title: Role::GUEST_TITLE)).to be(false)
      expect(role.errors.details[:title]).to include(error: :reserved_for_guests)
    end

    it 'leaves a billable role saved with it before savable' do
      taken = create(:role, organisation: organisation, title: 'Kunde')
      taken.update_column(:title, Role::GUEST_TITLE)

      expect(taken.reload).not_to be_guest
      expect(taken.update(title: 'Legacy guest')).to be(true)
      expect(described_class.guest_for(organisation)).not_to eq(taken)
    end
  end
end
