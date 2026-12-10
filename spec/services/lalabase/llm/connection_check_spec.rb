# frozen_string_literal: true

# What: Unit spec for Lalabase::Llm::ConnectionCheck — the org-side connection probe
#   (doc/ki_bereich_navigation_plan.md S7, decision E3, gaps L6/L10).
# Type: Service spec — outcome classification, gate behaviour, persistence.
# Why (philosophy): The version this replaces answered the wrong question twice and
#   remembered nothing. It ran through the GATED seam, so it refused the organisation
#   that was configuring itself (AI still off) and the one whose quota was gone —
#   neither of which is a statement about the access. And its result lived exactly as
#   long as one flash, which is why the hub card could not report a broken access at all.
#   Both halves are invisible in a happy-path test, so they are what this file is about.
# Contract: probes GATE-FREE; lists models, then asks for one tiny answer; classifies
#   into exactly four outcomes; names a failure only for the organisation's own access
#   at an endpoint nobody typed;
#   stores ok/failed plus a timestamp on the organisation and NEVER the provider's
#   error text.

require 'rails_helper'

RSpec.describe Lalabase::Llm::ConnectionCheck do
  let(:organisation) { create(:organisation, :ai_disabled) }

  # instance_double verifies the method really exists — a probe stubbed on a name the
  # providers no longer carry would make every example here vacuously green.
  def stub_probe(listing, answer: true, customer_endpoint: false, own_access: true)
    probe = instance_double(Lalabase::Llm::OpenAiProvider, customer_endpoint?: customer_endpoint,
                                                           billing_credential: nil)
    allow(probe).to receive(:connectivity_check) { listing.is_a?(Exception) ? raise(listing) : listing }
    allow(probe).to receive(:answer_check) { answer.is_a?(Exception) ? raise(answer) : answer }
    allow(Lalabase::Llm::Factory).to receive(:chat_probe).with(organisation).and_return(probe)
    allow(Lalabase::Llm::Factory).to receive(:own_chat_access?).with(organisation).and_return(own_access)
    probe
  end

  describe 'the gates it deliberately does not run through (L6)' do
    # ⚠️ This service can only be held to WHICH SEAM it calls, never to whether that
    # seam is gated — #stub_probe replaces the seam, so a gate re-added inside
    # Factory.chat_probe is invisible from here. Measured, not assumed: with
    # ensure_ai_enabled! put back into .chat_probe, every example in this file stayed
    # green. The gate-free property itself is pinned where it lives, on the real seam,
    # in spec/services/lalabase/llm/factory_spec.rb (".chat_probe (the diagnostic
    # exception)").
    it 'takes the gate-free seam rather than the gated one' do
      allow(Lalabase::Llm::Factory).to receive(:for_chat)
      stub_probe(true)

      described_class.call(organisation: organisation)

      expect(Lalabase::Llm::Factory).to have_received(:chat_probe).with(organisation)
      expect(Lalabase::Llm::Factory).not_to have_received(:for_chat)
    end
  end

  describe 'the four outcomes' do
    it 'reports :ok when the provider answers' do
      stub_probe(true)

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :ok, ok?: true)
    end

    # Kept apart from :error on purpose: the request SUCCEEDED and came back empty,
    # which points at a key without model access rather than at a wrong key.
    it 'reports :no_models when the request went through but returned nothing' do
      stub_probe(false)

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :no_models, ok?: false)
    end

    it 'reports :missing_credential when no access resolves at all' do
      allow(Lalabase::Llm::Factory).to receive(:chat_probe)
        .and_raise(Lalabase::Llm::Factory::MissingCredentialError, 'none')

      expect(described_class.call(organisation: organisation).outcome).to eq(:missing_credential)
    end

    it 'reports :error for anything else and does not raise' do
      stub_probe(Lalabase::Llm::Provider::AuthError.new('401 bad key'))

      expect { described_class.call(organisation: organisation) }.not_to raise_error
      expect(described_class.call(organisation: organisation).outcome).to eq(:error)
    end

    # Breadth is the point: a malformed service-account JSON surfaces as a raw parser
    # error, and a hand-typed endpoint can fail in ways no provider maps. A diagnostic
    # button that 500s on a broken access is worse than no button.
    it 'survives an error no provider maps' do
      stub_probe(ArgumentError.new('unexpected token'))

      expect(described_class.call(organisation: organisation).outcome).to eq(:error)
    end

    it 'names the resolved provider so the flash can label it' do
      organisation.update!(ai_provider: 'anthropic')
      stub_probe(true)

      expect(described_class.call(organisation: organisation).provider_name).to eq('anthropic')
    end
  end

  # Listing the models proves the key and the address, not that the model takes a
  # chat. On 2026-12-09 Anthropic refused every chat of an organisation (the 400 for
  # `temperature`) while this check, which only listed models, stayed green.
  describe 'the answer it asks for' do
    it 'asks the model for an answer once the models listed' do
      probe = stub_probe(true)

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :ok)
      expect(probe).to have_received(:answer_check)
    end

    it 'does not ask when no models came back' do
      probe = stub_probe(false)

      described_class.call(organisation: organisation)

      expect(probe).not_to have_received(:answer_check)
    end

    it 'fails when the models list but the chat is refused' do
      stub_probe(true, answer: Lalabase::Llm::Provider::RequestRefusedError.new('400 temperature: Extra inputs'))

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :error, ok?: false)
      expect(organisation.reload.ai_connection_failed?).to be(true)
    end

    # A package rung or a system credential refuses chats as well (the 400 for
    # `temperature` hit them too): listing its models alone would be the false green
    # again, for an organisation whose chats run there.
    it "asks an operator's access for an answer while the organisation may chat there" do
      organisation.update!(ai_enabled: true)
      probe = stub_probe(true, own_access: false)

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :ok)
      expect(probe).to have_received(:answer_check)
    end

    # The answer is booked nowhere. An organisation that may not chat on the operator's
    # access would spend the operator's tokens past the opt-in, and every new account
    # would be another free channel to that key.
    it "does not ask an operator's access while AI is off for the organisation" do
      probe = stub_probe(true, own_access: false)

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :ok)
      expect(probe).not_to have_received(:answer_check)
    end

    it "does not ask an operator's access once the quota is spent" do
      organisation.update!(ai_enabled: true)
      probe = stub_probe(true, own_access: false)
      allow(Lalabase::Llm::Gate).to receive(:ensure_within_quota!)
        .and_raise(Lalabase::Llm::QuotaExceededError, 'AI quota exhausted')

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :ok)
      expect(probe).not_to have_received(:answer_check)
    end

    # Its own key pays: the opt-in and the quota are no question there, and "configure
    # first, switch on afterwards" is the order the check exists for.
    it 'asks the own access for an answer while AI is still off' do
      probe = stub_probe(true)

      described_class.call(organisation: organisation)

      expect(probe).to have_received(:answer_check)
    end
  end

  # The flash says more than "failed" only where the address is nobody's typing: the
  # fixed endpoint of Anthropic, OpenAI or Google, or an operator's. Behind an address
  # the customer typed, the words of a failure say which ports it reaches.
  describe 'what a failure may name' do
    it 'names a rejected key' do
      stub_probe(Lalabase::Llm::Provider::AuthError.new('401 invalid x-api-key'))

      expect(described_class.call(organisation: organisation)).to have_attributes(reason: :key_rejected, detail: nil)
    end

    it 'names a reached limit' do
      stub_probe(Lalabase::Llm::Provider::RateLimitError.new('429'))

      expect(described_class.call(organisation: organisation)).to have_attributes(reason: :rate_limited, detail: nil)
    end

    # The case of 2026-12-09: the provider's own sentence was the whole diagnosis.
    it 'passes the words of a refused request on, on one line' do
      stub_probe(Lalabase::Llm::Provider::RequestRefusedError.new(
                   "400 This API key is not scoped to a workspace,\n  so add the header"
                 ))

      expect(described_class.call(organisation: organisation)).to have_attributes(
        reason: :refused, detail: '400 This API key is not scoped to a workspace, so add the header'
      )
    end

    it 'cuts the words of a refused request' do
      stub_probe(true, answer: Lalabase::Llm::Provider::RequestRefusedError.new("400 #{'x' * 1000}"))

      expect(described_class.call(organisation: organisation).detail.length).to eq(described_class::DETAIL_LIMIT)
    end

    it 'names nothing behind an endpoint the customer typed' do
      stub_probe(Lalabase::Llm::Provider::RequestRefusedError.new('400 connect to 10.0.0.5:6379 refused'),
                 customer_endpoint: true)

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :error, reason: nil,
                                                                                  detail: nil)
    end

    # The words of an operator's access are the operator's: its endpoint, its
    # account's state. And the key a named rejection sends the admin to is not theirs.
    it "names nothing on an operator's access" do
      stub_probe(Lalabase::Llm::Provider::RequestRefusedError.new(
                   '400 for POST https://llm.internal.example:8443/v1/chat/completions'
                 ), own_access: false)

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :error, reason: nil,
                                                                                  detail: nil)
    end

    # Google's token mint timed out: nobody judged the key, so the admin must not be
    # sent to check it.
    it 'does not call an auth backend it never reached a rejected key' do
      stub_probe(Lalabase::Llm::Provider::AuthTransportError.new('google token mint failed (transport): Timeout::Error'))

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :error, reason: nil)
    end

    it 'names nothing for a failure no provider maps' do
      stub_probe(Lalabase::Llm::Provider::Error.new('Connection refused - connect(2)'))

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :error, reason: nil)
    end

    it 'names nothing when the provider could not be built' do
      allow(Lalabase::Llm::Factory).to receive(:chat_probe).and_raise(JSON::ParserError, 'unexpected token')

      expect(described_class.call(organisation: organisation)).to have_attributes(outcome: :error, reason: nil)
    end
  end

  describe 'what it writes (L10)' do
    it 'stores the ok verdict and when it was reached' do
      stub_probe(true)

      before = Time.current
      described_class.call(organisation: organisation)

      expect(organisation.reload.ai_connection_status).to eq(Organisation::AI_CONNECTION_OK)
      # The timestamp is what "zuletzt geprüft am …" renders, so it has to be THIS
      # check's time — a column that merely stopped being nil would satisfy a presence
      # assertion while reporting a check from last year.
      expect(organisation.ai_connection_checked_at).to be_between(before, Time.current)
    end

    it 'stores the failed verdict for every non-ok outcome' do
      stub_probe(false)
      described_class.call(organisation: organisation)
      expect(organisation.reload.ai_connection_failed?).to be(true)

      stub_probe(Lalabase::Llm::Provider::AuthError.new('401'))
      described_class.call(organisation: organisation)
      expect(organisation.reload.ai_connection_failed?).to be(true)
    end

    # ⚠️ The one rule that is not about correctness but about what ends up in a column
    # the hub renders. A provider error can carry the endpoint, a request id and — on a
    # misconfigured openai_compatible endpoint — whatever a stranger's server chose to
    # write. The reason belongs in a flash, read once; the column holds a verdict.
    it 'never stores the provider error text, only the verdict' do
      stub_probe(Lalabase::Llm::Provider::AuthError.new('401 from https://evil.example/v1 — key sk-abc'))

      result = described_class.call(organisation: organisation)

      expect(result.message).to include('evil.example')
      expect(organisation.reload.ai_connection_status).to eq(Organisation::AI_CONNECTION_FAILED)
      expect(Organisation.column_names.grep(/ai_connection/).map { |c| organisation[c].to_s })
        .to all(satisfy { |value| value.exclude?('evil.example') && value.exclude?('sk-abc') })
    end

    # A verdict recorded from a diagnostic must not be able to be blocked by an
    # unrelated column being out of shape — that would report green while the hub
    # stayed silent, which is the one combination nobody could debug.
    it 'records even when the organisation would not pass validation' do
      stub_probe(true)
      organisation.update_columns(name: nil)

      described_class.call(organisation: organisation)

      expect(organisation.reload.ai_connection_ok?).to be(true)
    end

    # The protocol records DECISIONS somebody made about the processing. A probe changes
    # nothing, and anyone may press the button repeatedly — rows here would bury the
    # entries the page exists for.
    it 'writes no protocol row' do
      stub_probe(true)

      expect { described_class.call(organisation: organisation) }
        .not_to(change { ActsAsTenant.with_tenant(organisation) { Activity.count } })
    end
  end
end
