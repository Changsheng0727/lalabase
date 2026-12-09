# frozen_string_literal: true

# A successor proposed for a conversation in which somebody is alone. An admin
# names a candidate for the whole organisation; a job writes one row per
# conversation in which somebody reads and is alone, and that person accepts or
# declines it. Purely additive.
#
# One open proposal per conversation (decision empty): a new one replaces it.
# A decided row stays, so a declined candidate is not proposed there again.
# The rows go with the organisation, the conversation and the candidate. Who
# proposed and who decided stay references that an erased account empties.
class CreateConversationSuccessorProposals < ActiveRecord::Migration[8.1]
  def change
    create_table :conversation_successor_proposals, id: :uuid do |t|
      t.references :organisation, type: :uuid, null: false, index: true,
                                  foreign_key: { on_delete: :cascade }
      t.references :conversation, type: :uuid, null: false, index: true,
                                  foreign_key: { on_delete: :cascade }
      t.references :candidate, type: :uuid, null: false, index: true,
                               foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :proposed_by, type: :uuid, null: true, index: false,
                                 foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :decided_by, type: :uuid, null: true, index: false,
                                foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :decision
      t.datetime :decided_at
      t.timestamps
      # An OR chain, not IN: PostgreSQL prints an IN list differently after a
      # schema load, and db/schema.rb would not survive its own round trip.
      t.check_constraint "decision IS NULL OR decision = 'accepted' OR decision = 'declined'",
                         name: 'conversation_successor_proposals_decision'
    end
    add_index :conversation_successor_proposals, :conversation_id,
              unique: true, where: 'decision IS NULL',
              name: 'index_conversation_successor_proposals_one_open'
  end
end
