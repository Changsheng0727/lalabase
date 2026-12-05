# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SmartFolderRuleGroup, type: :model do
  describe '#description' do
    it 'joins the descriptions of its rules' do
      group = described_class.new
      rules = [
        instance_double(SmartFolderRule, description: 'first rule'),
        instance_double(SmartFolderRule, description: 'second rule')
      ]
      allow(group).to receive(:smart_folder_rules).and_return(rules)

      expect(group.description).to eq('first rule UND second rule')
    end

    it 'uses the empty-group fallback when there are no rules' do
      group = described_class.new
      allow(group).to receive(:smart_folder_rules).and_return([])

      expect(group.description).to eq('Leere Regelgruppe')
    end
  end
end
