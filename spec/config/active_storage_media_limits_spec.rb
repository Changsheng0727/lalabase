# frozen_string_literal: true

require 'rails_helper'

# Contract: config/initializers/active_storage_media_limits.rb reaches the classes Active
# Storage runs. The gate, the note and the answer of a refusal are attached to Rails' own
# classes from a to_prepare block; a class that is renamed in a Rails update, or a block
# that no longer runs, would leave every image decoded as before and no page would look
# different.
#
# Asserted against the classes as they are loaded, not against the initializer's text.
# The behaviour behind each line has a spec of its own:
#   spec/models/media_limits/decode_gate_spec.rb, refusal_note_spec.rb,
#   spec/requests/active_storage/representation_ceiling_spec.rb.
RSpec.describe 'Active Storage media limits wiring', :ci_guard do
  # A prepended module stands in front of its class in the ancestors, so its method runs
  # first and reaches the original through super.
  def in_front?(klass, mod)
    ancestors = klass.ancestors
    ancestors.include?(mod) && ancestors.index(mod) < ancestors.index(klass)
  end

  it 'puts the gate in front of the one method every variant is made by' do
    expect(in_front?(ActiveStorage::Variation, MediaLimits::DecodeGate)).to be(true)
    expect(ActiveStorage::Variation.instance_method(:transform).owner).to eq(MediaLimits::DecodeGate)
  end

  it 'puts the note in front of both kinds of variant' do
    [ActiveStorage::VariantWithRecord, ActiveStorage::Variant].each do |variant_class|
      expect(in_front?(variant_class, MediaLimits::RefusalNote)).to be(true), variant_class.name
      expect(variant_class.instance_method(:processed).owner).to eq(MediaLimits::RefusalNote), variant_class.name
    end
  end

  it 'leaves a preview without a note of its own: its picture is a blob with a variant' do
    expect(ActiveStorage::Preview.ancestors).not_to include(MediaLimits::RefusalNote)
  end

  # Each controller is asked by itself: one that stopped inheriting from the base, or
  # declared a rescue of its own in front, would answer with an error page again.
  [ActiveStorage::Representations::RedirectController, ActiveStorage::Representations::ProxyController].each do |controller|
    it "answers a refusal with the placeholder in #{controller.name}" do
      expect(controller.ancestors).to include(MediaRefusalResponse)

      handlers = controller.rescue_handlers.select { |error_name, _| error_name == 'MediaLimits::Refused' }
      expect(handlers).to eq([['MediaLimits::Refused', :lead_to_placeholder]])
    end

    # rescue_from asks the handlers from the last one declared; a wider one declared
    # later would take the refusal first.
    it "lets no later handler of #{controller.name} take the refusal first" do
      names = controller.rescue_handlers.map(&:first)
      later = names.drop(names.index('MediaLimits::Refused') + 1)

      expect(later.map(&:constantize).select { |error| error >= MediaLimits::Refused }).to be_empty
    end
  end

  it 'serves the placeholder from the asset pipeline' do
    expect(Rails.application.assets_manifest.find_sources(MediaRefusalResponse::PLACEHOLDER).first)
      .to include('<svg')
  end

  it 'keeps the refusal an error a TransformJob discards' do
    handler = ActiveStorage::TransformJob.rescue_handlers.find { |error_name, _| error_name == 'ActiveStorage::UnrepresentableError' }

    expect(handler).to be_present
    expect(MediaLimits::Refused).to be < ActiveStorage::UnrepresentableError
  end
end
