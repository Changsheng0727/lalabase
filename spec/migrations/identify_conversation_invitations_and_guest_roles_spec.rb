# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261207130000_identify_conversation_invitations_and_guest_roles')

RSpec.describe IdentifyConversationInvitationsAndGuestRoles, :ci_guard do
  it 'classifies existing links, replaces their pending tokens and preserves custom roles' do
    connection = ApplicationRecord.connection
    connection.transaction(requires_new: true) do
      connection.execute(<<~SQL)
        CREATE TEMP TABLE invitations (id integer PRIMARY KEY, token text, accepted_at timestamp);
        CREATE TEMP TABLE conversation_invitations (invitation_id integer);
        CREATE TEMP TABLE roles (title text, billable boolean, is_default boolean);
        INSERT INTO invitations VALUES (1, 'linked', NULL), (2, 'accepted', NOW()), (3, 'ordinary', NULL);
        INSERT INTO conversation_invitations VALUES (1), (2);
        INSERT INTO roles VALUES ('guest', false, true);
      SQL

      described_class.new.migrate(:up)

      rows = connection.select_rows('SELECT token, conversation_only FROM invitations ORDER BY id')
      expect(rows.first).to match([/\A[0-9a-f]{32}\z/, true])
      expect(rows.drop(1)).to eq([['accepted', true], ['ordinary', false]])
      expect(connection.select_rows('SELECT guest, title, is_default FROM roles')).to eq([[false, 'guest', true]])
      raise ActiveRecord::Rollback
    end
  end
end
