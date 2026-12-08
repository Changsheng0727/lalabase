# frozen_string_literal: true

require 'rails_helper'

# The invitation mail is the only thing standing between an invited address and
# an account, and it is delivered with deliver_later: nothing in the request
# path notices when it fails. These examples render it for real.
RSpec.describe InvitationMailer, type: :mailer do
  let(:organisation) { create(:organisation, name: 'Acme') }
  let(:inviter)      { create(:user, first_name: 'Wilma', last_name: 'Putzen') }
  let(:invitation) do
    ActsAsTenant.with_tenant(organisation) do
      create(:invitation, organisation: organisation, inviter: inviter,
                          email: 'new.user@example.com', token: 'tok3n4acme')
    end
  end

  let(:mail) { described_class.with(invitation: invitation).invite_email }

  it 'renders instead of raising MissingTemplate' do
    expect { mail.body }.not_to raise_error
  end

  it 'is addressed to the invited address' do
    expect(mail.to).to eq(['new.user@example.com'])
  end

  it 'carries the accept link for this invitation token' do
    expect(mail.body.encoded).to include(
      organisation_accept_invitation_url(organisation_id: organisation.id, token: 'tok3n4acme')
    )
  end

  it 'names the inviter' do
    expect(mail.body.encoded).to include('Wilma').and include('Putzen')
  end

  # The layout already emits <html><body>. A template that emits its own would
  # nest a second document inside the first, which mail clients render badly.
  it 'emits exactly one html document' do
    expect(mail.body.encoded.scan(/<html/i).size).to eq(1)
  end

  %i[de en].each do |locale|
    it "renders subject and body in #{locale} with no missing translations" do
      I18n.with_locale(locale) do
        rendered = described_class.with(invitation: invitation).invite_email
        expect(rendered.subject).to be_present
        expect(rendered.subject).not_to include('translation missing')
        expect(rendered.body.encoded).not_to include('translation missing')
        expect(rendered.body.encoded).not_to include('translation_missing')
      end
    end
  end

  # The mail is written in the language of the invitation. It is rendered in a job, and
  # a job carries the language of the request that enqueued it: the inviter's.
  describe 'the language of the invitation' do
    def rendered_in(surrounding, invitation_locale)
      invitation.update_column(:locale, invitation_locale)
      I18n.with_locale(surrounding) { described_class.with(invitation: invitation).invite_email.tap(&:body) }
    end

    def subject_in(locale) = I18n.t('invitation_mailer.invite_email.subject', locale: locale)
    def greeting_in(locale) = I18n.t('views.organisations.invitation_mailer.invite_email.greeting', locale: locale)

    it 'has a subject and a greeting that differ between the languages' do
      expect(subject_in(:de)).not_to eq(subject_in(:en))
      expect(greeting_in(:de)).not_to eq(greeting_in(:en))
    end

    it 'writes subject and body in English for an English invitation sent from a German page' do
      mail = rendered_in(:de, 'en')

      expect(mail.subject).to eq(subject_in(:en))
      expect(mail.body.encoded).to include(greeting_in(:en))
      expect(mail.body.encoded).not_to include(greeting_in(:de))
    end

    it 'writes subject and body in German for a German invitation sent from an English page' do
      mail = rendered_in(:en, 'de')

      expect(mail.subject).to eq(subject_in(:de))
      expect(mail.body.encoded).to include(greeting_in(:de))
      expect(mail.body.encoded).not_to include(greeting_in(:en))
    end

    it 'follows the surrounding language for an invitation that names none, as before' do
      expect(rendered_in(:en, nil).subject).to eq(subject_in(:en))
      expect(rendered_in(:de, nil).subject).to eq(subject_in(:de))
    end

    it 'follows the surrounding language for a stored language the application does not know' do
      expect(rendered_in(:en, 'fr').subject).to eq(subject_in(:en))
    end

    it 'hands the surrounding language back' do
      I18n.with_locale(:de) do
        described_class.with(invitation: invitation.tap { |i| i.update_column(:locale, 'en') }).invite_email.body
        expect(I18n.locale).to eq(:de)
      end
    end
  end

  # An invitation sent for a conversation (as a guest) names who invited this time and the
  # organisation, and nothing of the conversation: whoever holds the address learns who
  # asked and where, not what was written.
  describe 'an invitation into a conversation' do
    let(:resender) { create(:user, first_name: 'Rita', last_name: 'Rückfrage') }
    let(:guest_invitation) do
      ActsAsTenant.with_tenant(organisation) do
        create(:invitation, organisation: organisation, inviter: inviter, email: 'gast@example.com',
                            role: Role.guest_for(organisation), conversation_only: true, locale: 'de').tap do |invitation|
          conversation = create(:conversation, organisation: organisation, creator: inviter, title: 'Angebot Herbstkatalog')
          create(:conversation_post, conversation: conversation, user: inviter, body: 'Die Preise stehen auf Seite vier.')
          create(:conversation_invitation, conversation: conversation, invitation: invitation, added_by: inviter)
        end
      end
    end

    def text_of(mail) = Nokogiri::HTML(mail.html_part&.body&.decoded || mail.body.decoded).text.squish

    it 'names the person who invited this time and the organisation, in subject and body' do
      mail = described_class.with(invitation: guest_invitation, inviter: resender).invite_email

      expect(mail.subject).to eq('Rita Rückfrage hat dich zu Acme eingeladen')
      expect(text_of(mail)).to include(
        I18n.t('views.organisations.invitation_mailer.invite_email.intro_guest', name: 'Rita Rückfrage', organisation: 'Acme',
                                                                                 locale: :de)
      )
      expect(text_of(mail)).not_to include('Wilma')
    end

    it 'names the inviter of the invitation where the caller names nobody' do
      mail = described_class.with(invitation: guest_invitation).invite_email

      expect(mail.subject).to eq('Wilma Putzen hat dich zu Acme eingeladen')
    end

    # The name everybody else is shown (User#display_name), never an empty one.
    it 'names an inviter without a name as the others see them' do
      resender.update_columns(first_name: '', last_name: '')
      mail = described_class.with(invitation: guest_invitation, inviter: resender).invite_email
      name = resender.display_name

      expect(name).to be_present
      expect(mail.subject).to eq("#{name} hat dich zu Acme eingeladen")
      expect(text_of(mail)).to include(
        I18n.t('views.organisations.invitation_mailer.invite_email.intro_guest', name: name, organisation: 'Acme', locale: :de)
      )
    end

    it 'carries nothing of the conversation' do
      mail = described_class.with(invitation: guest_invitation, inviter: resender).invite_email
      whole = "#{mail.subject} #{mail.body.decoded}"

      expect(whole).not_to include('Herbstkatalog')
      expect(whole).not_to include('Seite vier')
      expect(whole).to include(guest_invitation.token)
    end
  end

  it 'does not sign off with a placeholder app name' do
    expect(mail.body.encoded).not_to match(/DeineApp|YourApp/)
  end
end
