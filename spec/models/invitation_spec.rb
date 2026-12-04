# frozen_string_literal: true

# Invitation#out_of_date? is the ONLY expiry gate for token registrations
# (users/registrations_controller — the previous code called a non-existent
# `expired?` and 500ed every brand-new user arriving via invitation link).
# These boundary specs pin the 3-day TTL against off-by-one mutations
# (`<` ↔ `<=`) and against silent renames of the method.
require 'rails_helper'

RSpec.describe Invitation, :ci_guard, type: :model do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  describe '#out_of_date? (3-day TTL boundary)' do
    around { |example| freeze_time { example.run } }

    it 'is out of date one second past the 3-day mark (n+1)' do
      invitation = create(:invitation, organisation: organisation, sent_at: 3.days.ago - 1.second)
      expect(invitation.out_of_date?).to be(true)
    end

    it 'is NOT out of date exactly at the 3-day mark (n — strict <)' do
      invitation = create(:invitation, organisation: organisation, sent_at: 3.days.ago)
      expect(invitation.out_of_date?).to be(false)
    end

    it 'is NOT out of date one second before the 3-day mark (n-1)' do
      invitation = create(:invitation, organisation: organisation, sent_at: 3.days.ago + 1.second)
      expect(invitation.out_of_date?).to be(false)
    end

    # Conservative nil handling: a never-sent invitation has nothing proving
    # its freshness — and `nil < time` would crash the registration flow.
    it 'treats a missing sent_at as out of date instead of crashing' do
      invitation = build(:invitation, organisation: organisation, sent_at: nil)
      expect(invitation.out_of_date?).to be(true)
    end
  end

  # The token is the whole credential of an invitation link: whoever holds it
  # can accept. Its uniqueness is held twice, and each layer is pinned alone.
  describe 'token' do
    it 'is generated on create when none is given' do
      invitation = create(:invitation, organisation: organisation, token: nil)
      expect(invitation.token).to match(/\A\h{20}\z/)
    end

    it 'keeps an explicitly given token' do
      expect(create(:invitation, organisation: organisation, token: 'given-token').token).to eq('given-token')
    end

    it 'is not regenerated on update' do
      invitation = create(:invitation, organisation: organisation, token: nil)
      expect { invitation.update!(accepted_at: Time.current) }.not_to(change { invitation.reload.token })
    end

    it 'differs between invitations' do
      tokens = Array.new(2) { create(:invitation, organisation: organisation, token: nil).token }
      expect(tokens.uniq.size).to eq(2)
    end

    it 'is rejected by the model when already taken' do
      create(:invitation, organisation: organisation, token: 'taken')
      duplicate = build(:invitation, organisation: organisation, token: 'taken')

      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:token]).to be_present
    end

    # Across organisations too: the token alone finds the invitation (without a
    # tenant), so it must be globally unique, not per organisation.
    it 'is rejected by the model when taken in another organisation' do
      ActsAsTenant.with_tenant(create(:organisation)) { create(:invitation, token: 'taken') }
      ActsAsTenant.current_tenant = organisation

      expect(build(:invitation, organisation: organisation, token: 'taken')).not_to be_valid
    end

    it 'is rejected by the database when the model validation is bypassed' do
      create(:invitation, organisation: organisation, token: 'taken')
      racer = build(:invitation, organisation: organisation, token: 'taken')

      expect { racer.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  describe 'email' do
    it 'is required' do
      invitation = build(:invitation, organisation: organisation, email: '')
      expect(invitation).not_to be_valid
      expect(invitation.errors[:email]).to be_present
    end

    %w[plain-text two@@example.com].each do |bad|
      it "rejects #{bad.inspect}" do
        invitation = build(:invitation, organisation: organisation, email: bad)
        expect(invitation).not_to be_valid
        expect(invitation.errors[:email]).to be_present
      end
    end

    it 'accepts an ordinary address' do
      expect(build(:invitation, organisation: organisation, email: 'person@example.com')).to be_valid
    end
  end

  # The model declares the inviter optional, the schema does not
  # (inviter_id NOT NULL, no foreign key). Pinned so a change on either side
  # is a decision, not an accident.
  describe 'inviter' do
    it 'is not required by the model' do
      expect(build(:invitation, organisation: organisation, inviter: nil)).to be_valid
    end

    it 'is required by the database' do
      expect { create(:invitation, organisation: organisation, inviter: nil) }
        .to raise_error(ActiveRecord::NotNullViolation)
    end
  end

  describe '.redeemable (SQL twin of out_of_date? and accepted?)' do
    around { |example| freeze_time { example.run } }

    def redeemable?(invitation)
      described_class.redeemable.exists?(invitation.id)
    end

    it 'excludes one second past the 3-day mark (n+1)' do
      invitation = create(:invitation, organisation: organisation, sent_at: 3.days.ago - 1.second)
      expect(redeemable?(invitation)).to be(false)
    end

    it 'includes exactly the 3-day mark, like out_of_date? (n)' do
      invitation = create(:invitation, organisation: organisation, sent_at: 3.days.ago)
      expect(redeemable?(invitation)).to be(true)
      expect(invitation.out_of_date?).to be(false)
    end

    it 'includes one second before the 3-day mark (n-1)' do
      invitation = create(:invitation, organisation: organisation, sent_at: 3.days.ago + 1.second)
      expect(redeemable?(invitation)).to be(true)
    end

    it 'excludes an accepted invitation' do
      invitation = create(:invitation, organisation: organisation, sent_at: 1.hour.ago, accepted_at: 1.minute.ago)
      expect(redeemable?(invitation)).to be(false)
    end

    it 'excludes a never-sent invitation' do
      invitation = build(:invitation, organisation: organisation, sent_at: nil)
      invitation.save!(validate: false)
      expect(redeemable?(invitation)).to be(false)
    end
  end

  describe '.pending and #accepted?' do
    it 'lists only invitations without accepted_at' do
      open_one = create(:invitation, organisation: organisation, accepted_at: nil)
      done = create(:invitation, organisation: organisation, accepted_at: 1.minute.ago)

      expect(described_class.pending).to contain_exactly(open_one)
      expect(open_one.accepted?).to be(false)
      expect(done.accepted?).to be(true)
    end
  end

  # The role acceptance gives. Optional: without one the default role applies.
  # Two rules, each held where a caller cannot forget it: the role is one of the
  # invitation's own organisation, and it is a role an invitation may carry
  # (Role#grantable_by_invitation?).
  describe 'role' do
    let(:role) { create(:role, organisation: organisation) }
    let(:elsewhere) { create(:organisation) }
    let(:foreign_role) { ActsAsTenant.with_tenant(elsewhere) { create(:role, organisation: elsewhere) } }
    let(:refusal) { I18n.t('member_management.invitation_role_refused') }

    it 'is optional' do
      expect(build(:invitation, organisation: organisation, role: nil)).to be_valid
    end

    it 'is a role of the organisation' do
      invitation = create(:invitation, organisation: organisation, role: role)

      expect(invitation.reload.role).to eq(role)
    end

    # Held twice under the tenant, and each layer is pinned alone: the tenant
    # check of the association (role_id) and the invitation's own rule (role).
    it 'refuses a role of another organisation under the tenant, twice' do
      invitation = build(:invitation, organisation: organisation, role_id: foreign_role.id)

      expect(invitation).not_to be_valid
      expect(invitation.errors.attribute_names).to contain_exactly(:role_id, :role)
      expect(invitation.errors.details[:role]).to eq([{ error: :invalid }])
    end

    # The sign-up form with a token arrives without a tenant: there the tenant
    # check sees every role, and only the invitation's own rule is left.
    it 'refuses a role of another organisation without a tenant' do
      ActsAsTenant.without_tenant do
        invitation = build(:invitation, organisation: organisation, role_id: foreign_role.id)

        expect(invitation).not_to be_valid
        expect(invitation.errors.details[:role]).to eq([{ error: :invalid }])
      end
    end

    it 'refuses a role of another organisation under that organisation as tenant' do
      invitation = create(:invitation, organisation: organisation)

      ActsAsTenant.with_tenant(elsewhere) do
        expect(invitation.update(role_id: foreign_role.id)).to be(false)
        expect(invitation.errors.details[:role]).to eq([{ error: :invalid }])
      end
      expect(invitation.reload.role_id).to be_nil
    end

    it 'refuses the id of no role' do
      invitation = build(:invitation, organisation: organisation, role_id: SecureRandom.uuid)

      expect(invitation).not_to be_valid
      expect(invitation.errors.details[:role]).to eq([{ error: :invalid }])
    end

    it 'refuses the account admin role with the one sentence' do
      invitation = build(:invitation, organisation: organisation, role: create(:admin_role, organisation: organisation))

      expect(invitation).not_to be_valid
      expect(invitation.errors[:base]).to eq([refusal])
    end

    it 'refuses a role with a right of the category accounts with the same sentence' do
      create(:permission, role: role, category: 'accounts', action: 'manage_users', allowed: true)
      invitation = build(:invitation, organisation: organisation, role: role.reload)

      expect(invitation).not_to be_valid
      expect(invitation.errors[:base]).to eq([refusal])
    end

    it 'says the sentence in German and in English, and they differ' do
      sentences = %i[de en].map { |locale| I18n.t('member_management.invitation_role_refused', locale: locale) }

      expect(sentences.uniq.size).to eq(2)
      expect(sentences).to all(be_a(String).and(match(/\A\S.{40,}\z/m)))
      expect(sentences.grep(/translation missing/i)).to be_empty
    end

    it 'accepts a role with rights outside that category' do
      create(:permission, role: role, category: 'projects', action: 'create_new_projects', allowed: true)

      expect(build(:invitation, organisation: organisation, role: role.reload)).to be_valid
    end

    # Both rules are asked when the role is named, not at every save: an
    # invitation whose role lost its place later can still be accepted (the
    # acceptance decides again what it gives) or withdrawn.
    it 'stays savable when its role lost its place after the invitation was sent' do
      invitation = create(:invitation, organisation: organisation, role: role)
      build(:permission, role: role, category: 'accounts', action: 'manage_users', allowed: true).save!(validate: false)

      expect(invitation.reload.update(accepted_at: Time.current)).to be(true)
    end

    it 'is asked again when the role is named anew' do
      invitation = create(:invitation, organisation: organisation, role: role)
      other = create(:role, organisation: organisation)
      build(:permission, role: other, category: 'accounts', action: 'close_account', allowed: true).save!(validate: false)

      expect(invitation.update(role: other.reload)).to be(false)
      expect(invitation.errors[:base]).to eq([refusal])
      expect(invitation.reload.role).to eq(role)
    end

    # The net below the model: whatever deletes the row of a role, the
    # invitation is left without one, never with the id of nothing.
    it 'is emptied by the database when the row of the role goes' do
      key = described_class.connection.foreign_keys('invitations').find { |foreign_key| foreign_key.column == 'role_id' }
      expect(key).to have_attributes(to_table: 'roles', on_delete: :nullify)

      invitation = create(:invitation, organisation: organisation, role: role)
      Role.where(id: role.id).delete_all

      expect(invitation.reload.role_id).to be_nil
    end
  end

  describe 'language' do
    it 'is optional: an invitation without one behaves as before' do
      expect(build(:invitation, organisation: organisation, locale: nil)).to be_valid
    end

    it 'takes every language the application offers' do
      I18n.available_locales.each do |locale|
        expect(build(:invitation, organisation: organisation, locale: locale.to_s)).to be_valid
      end
    end

    ['fr', 'DE', 'de-DE', ' de', 'deutsch', ''].each do |value|
      it "refuses #{value.inspect}" do
        invitation = build(:invitation, organisation: organisation, locale: value)

        expect(invitation).not_to be_valid
        expect(invitation.errors.attribute_names).to eq([:locale])
      end
    end

    # Asked when the language is named, not at every save. An invitation whose stored
    # language left the configuration is still written when it is sent again and when
    # it is accepted; checked there, both would fail on a value nobody can change then.
    describe 'a stored language the application no longer offers' do
      let(:invitation) { create(:invitation, organisation: organisation, locale: 'en', sent_at: 1.hour.ago) }

      before { invitation.update_column(:locale, 'fr') }

      it 'does not stop another write of the invitation' do
        invitation.reload

        expect(invitation.update(sent_at: Time.current)).to be(true)
        expect(invitation.update(accepted_at: Time.current)).to be(true)
        expect(invitation.reload.locale).to eq('fr')
      end

      it 'is still refused when it is named again' do
        invitation.reload
        invitation.locale = 'it'

        expect(invitation).not_to be_valid
        expect(invitation.errors.attribute_names).to eq([:locale])
      end

      it 'can be replaced by a language the application offers' do
        expect(invitation.reload.update(locale: 'de')).to be(true)
      end
    end

    it 'names the field in German and in English' do
      names = %i[de en].map { |locale| I18n.with_locale(locale) { described_class.human_attribute_name(:locale) } }

      expect(names).to eq(['Sprache der Einladung', 'Language of the invitation'])
    end

    describe '#known_locale' do
      it 'is the language as I18n names it' do
        expect(build(:invitation, locale: 'en').known_locale).to eq(:en)
      end

      it 'is nil without a language' do
        expect(build(:invitation, locale: nil).known_locale).to be_nil
      end

      it 'is nil for a stored language the application does not know' do
        invitation = create(:invitation, organisation: organisation)
        invitation.update_column(:locale, 'fr')

        expect(invitation.reload.known_locale).to be_nil
      end
    end

    describe '.locale_for_token' do
      let!(:invitation) { create(:invitation, organisation: organisation, token: 'tok3n-with-a-language', locale: 'en') }

      it 'answers the language of the invitation the token names' do
        expect(described_class.locale_for_token('tok3n-with-a-language')).to eq(:en)
      end

      it 'answers without a tenant and under another organisation as tenant' do
        ActsAsTenant.current_tenant = nil
        expect(described_class.locale_for_token('tok3n-with-a-language')).to eq(:en)

        ActsAsTenant.with_tenant(create(:organisation)) do
          expect(described_class.locale_for_token('tok3n-with-a-language')).to eq(:en)
        end
      end

      it 'still answers for an invitation that was accepted or ran out' do
        invitation.update_columns(accepted_at: 1.day.ago, sent_at: 1.year.ago)

        expect(described_class.locale_for_token('tok3n-with-a-language')).to eq(:en)
      end

      it 'answers nil for an invitation without a language' do
        invitation.update_column(:locale, nil)

        expect(described_class.locale_for_token('tok3n-with-a-language')).to be_nil
      end

      it 'answers nil for a stored language the application does not know' do
        invitation.update_column(:locale, 'fr')

        expect(described_class.locale_for_token('tok3n-with-a-language')).to be_nil
      end

      # Whatever a request sends as `token`. Only a text names an invitation; every
      # other shape is no invitation, and none of them is an error.
      {
        'nil' => nil,
        'an empty text' => '',
        'blanks' => '   ',
        'an unknown text' => 'nobody-sent-this',
        'a text with a NUL byte' => "tok3n-with-a-language\u0000",
        'bytes that are no UTF-8' => "tok3n\xFF".b.force_encoding(Encoding::UTF_8),
        'bytes that are no UTF-8 in a text that calls itself binary' => "tok3n\xFF".b,
        'bytes that are no UTF-8 in a text of another encoding' => "tok3n\xE9".b.force_encoding(Encoding::ISO_8859_1),
        'a hash' => { 'a' => 'tok3n-with-a-language' },
        'request parameters' => ActionController::Parameters.new(a: 'tok3n-with-a-language'),
        'a list' => ['tok3n-with-a-language'],
        'a number' => 1,
        'a symbol' => :'tok3n-with-a-language'
      }.each do |shape, value|
        it "answers nil for #{shape}" do
          expect(described_class.locale_for_token(value)).to be_nil
        end
      end

      # A text that calls itself binary is valid in its own encoding whatever it holds,
      # and the database refuses its bytes: they are read as the UTF-8 they would be sent as.
      it 'reads the bytes of a token, whatever encoding the text names' do
        expect(described_class.locale_for_token('tok3n-with-a-language'.b)).to eq(:en)
      end

      { 'a value that is no text' => { 'a' => '1' }, 'an empty text' => '', 'a text of spaces' => '   ',
        'a text with a NUL byte' => "tok3n\u0000",
        'bytes that are no UTF-8 in a text that calls itself binary' => "tok3n\xFF".b }.each do |shape, value|
        it "asks the database nothing for #{shape}" do
          queries = capture_sql { described_class.locale_for_token(value) }

          expect(queries).to be_empty
        end
      end

      it 'reads one column of one row' do
        queries = capture_sql { described_class.locale_for_token('tok3n-with-a-language') }

        expect(queries.size).to eq(1)
        expect(queries.first).to match(/SELECT "invitations"\."locale" FROM "invitations"/)
      end
    end
  end

  describe 'tenant scope' do
    it 'hides invitations of another organisation' do
      mine = create(:invitation, organisation: organisation)
      ActsAsTenant.with_tenant(create(:organisation)) { create(:invitation) }

      expect(described_class.all).to contain_exactly(mine)
    end
  end

  describe 'deleting the organisation' do
    it 'deletes its invitations' do
      create(:invitation, organisation: organisation)

      expect { ActsAsTenant.without_tenant { organisation.destroy! } }
        .to change { ActsAsTenant.without_tenant { described_class.count } }.by(-1)
    end
  end

  describe '#addressed_to?' do
    let(:invitation) { build(:invitation, organisation: organisation, email: 'Otto.Neu@Example.com') }

    it 'matches the invited address regardless of case and surrounding space' do
      expect(invitation.addressed_to?(' otto.neu@example.COM ')).to be(true)
    end

    it 'refuses any other address' do
      expect(invitation.addressed_to?('otto.neu@example.org')).to be(false)
    end

    it 'refuses a blank address, even against a blank invitation' do
      invitation.email = ''

      expect(invitation.addressed_to?('')).to be(false)
    end
  end
  # The one write of a pending invitation after it was sent. The request spec asks
  # the door, the concurrency spec the lock; here: what it takes and what it answers.
  describe '#change_while_pending' do
    let(:organisation) { create(:organisation) }
    let(:role) { ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Projektleitung') } }
    let(:other_role) { ActsAsTenant.with_tenant(organisation) { create(:role, organisation: organisation, title: 'Mitarbeit') } }
    let(:invitation) do
      ActsAsTenant.with_tenant(organisation) do
        create(:invitation, organisation: organisation, role: role, locale: 'de', sent_at: 1.hour.ago)
      end
    end

    around { |example| ActsAsTenant.with_tenant(organisation) { example.run } }

    it 'writes the role and answers true' do
      expect(invitation.change_while_pending(role: other_role)).to be(true)

      expect(invitation.reload.attributes.values_at('role_id', 'locale')).to eq([other_role.id, 'de'])
    end

    it 'writes the language and answers true' do
      expect(invitation.change_while_pending(locale: 'en')).to be(true)

      expect(invitation.reload.attributes.values_at('role_id', 'locale')).to eq([role.id, 'en'])
    end

    it 'takes the role away for nil' do
      expect(invitation.change_while_pending(role: nil)).to be(true)

      expect(invitation.reload.role_id).to be_nil
    end

    it 'takes nothing but the role and the language' do
      expect { invitation.change_while_pending(email: 'somebody.else@example.com') }.to raise_error(ArgumentError)
      expect { invitation.change_while_pending(accepted_at: nil) }.to raise_error(ArgumentError)
      expect { invitation.change_while_pending(role_id: other_role.id) }.to raise_error(ArgumentError)
    end

    it 'writes nothing for an accepted invitation and answers false without an error' do
      invitation.update!(accepted_at: 1.minute.ago)

      expect(invitation.change_while_pending(role: other_role, locale: 'en')).to be(false)

      expect(invitation.errors).to be_empty
      expect(invitation.reload.attributes.values_at('role_id', 'locale')).to eq([role.id, 'de'])
    end

    # The copy in hand says "pending"; the row says "accepted". The row decides.
    it 'reads the state from the row, not from the copy in hand' do
      described_class.where(id: invitation.id).update_all(accepted_at: Time.current)

      expect(invitation).not_to be_accepted
      expect(invitation.change_while_pending(locale: 'en')).to be(false)
      expect(invitation).to be_accepted
      expect(described_class.where(id: invitation.id).pick(:locale)).to eq('de')
    end

    it 'takes the lock of the row before it reads the state' do
      statements = capture_sql { invitation.change_while_pending(locale: 'en') }

      lock = statements.index { |sql| sql.match?(/FROM "invitations".*FOR UPDATE/m) }
      write = statements.index { |sql| sql.start_with?('UPDATE "invitations"') }
      expect(lock).not_to be_nil
      expect(write).to be > lock
    end

    it 'writes nothing for a language the application does not offer, and says which field' do
      expect(invitation.change_while_pending(locale: 'fr', role: other_role)).to be(false)

      expect(invitation.errors.attribute_names).to eq([:locale])
      expect(described_class.where(id: invitation.id).pick(:role_id, :locale)).to eq([role.id, 'de'])
    end

    # Only the invitation is locked, so a role can be deleted between the check and
    # the write. The database refuses the write then: a refusal, not an error.
    it 'refuses a role that was deleted between the check and the write, with nothing written' do
      allow(invitation).to receive(:role_fits_the_invitation).and_wrap_original do |check|
        check.call
        Role.where(id: other_role.id).delete_all
      end

      expect(invitation.change_while_pending(role: other_role, locale: 'en')).to be(false)

      expect(invitation.errors.attribute_names).to eq([:role])
      expect(described_class.where(id: invitation.id).pick(:role_id, :locale)).to eq([role.id, 'de'])
    end

    # The refused write would leave a transaction it joined unusable; it takes one of
    # its own, so a caller that wraps the change can go on.
    it 'leaves a transaction of its caller usable after that refusal' do
      allow(invitation).to receive(:role_fits_the_invitation).and_wrap_original do |check|
        check.call
        Role.where(id: other_role.id).delete_all
      end

      described_class.transaction do
        expect(invitation.change_while_pending(role: other_role)).to be(false)
        expect(described_class.where(id: invitation.id).pick(:role_id, :locale)).to eq([role.id, 'de'])
      end
    end

    it 'raises for an invitation that was withdrawn in between' do
      described_class.where(id: invitation.id).delete_all

      expect { invitation.change_while_pending(locale: 'en') }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it 'can still be changed after it ran out' do
      invitation.update!(sent_at: 1.year.ago)

      expect(invitation.change_while_pending(locale: 'en')).to be(true)
    end
  end
end
