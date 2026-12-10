# frozen_string_literal: true

require 'rails_helper'

# What: REST names a person with an account through Api::V1::PersonRef only (API 1.27.0).
# Why: a person built by hand ({ id:, name: user.display_name }) carries no picture, and a
#   client then shows initials where the web shows the picture. Nothing fails when a new
#   door forgets it: the endpoint answers, its spec reads the keys it knows. So REST spells
#   no name of an account itself, and every call of a serializer that REST shares with the
#   MCP tools hands in the answer's ref (they default to names only, for the tools).
RSpec.describe 'REST names people through Api::V1::PersonRef' do
  # me.show names the reader's own account, with no picture; PersonRef is the one place.
  # The notifications serializer is not read here: it spells names for the sentence of a
  # row (RowLine), which names no person as an object; its actor goes through the ref
  # (spec/requests/api/v1/notifications_spec.rb).
  def allowed_names = %w[app/controllers/api/v1/me_controller.rb app/services/api/v1/person_ref.rb]

  def shared_serializer_call
    /(?:Tickets::Serializer\.new|Notifications::Serializer\.rows?|TimeSessions::Serializer\.row)\((?:[^()]|\([^()]*\))*\)/m
  end

  # A person as REST used to build it by hand: a name taken from an account's display_name.
  # A meeting participant's display_name is a text of the meeting, no account.
  def hand_built_person = /\bname:\s*[\w.&]+display_name\b/

  def code_of(path) = Rails.root.join(path).readlines.reject { |line| line.strip.start_with?('#') }.join

  def rest_files
    Dir[Rails.root.join('app/controllers/api/v1/**/*.rb'), Rails.root.join('app/services/api/v1/**/*.rb')]
      .map { |path| Pathname(path).relative_path_from(Rails.root).to_s }.sort
  end

  # The serializers outside services/api/v1 whose people REST hands out.
  def shared_serializers = %w[app/services/tickets/serializer.rb app/services/meetings/serializer.rb app/services/time_sessions/serializer.rb]

  it 'spells no name of an account in REST or in the serializers it shares, outside PersonRef' do
    files = rest_files + shared_serializers - allowed_names
    offenders = files.select { |path| code_of(path).match?(hand_built_person) }

    expect(files.size).to be > 20
    expect(offenders).to be_empty, "name people through Api::V1::PersonRef: #{offenders.join(', ')}"
  end

  it 'hands the ref of the answer to every serializer REST shares with the MCP tools' do
    calls = rest_files.flat_map { |path| code_of(path).scan(shared_serializer_call).map { |call| [path, call] } }
    missing = calls.reject { |_path, call| call.include?('person_ref: person_ref') }

    expect(calls.size).to be >= 3
    expect(missing).to be_empty, "pass person_ref: person_ref in #{missing.map(&:first).uniq.join(', ')}"
  end

  it 'finds a hand-built person and a serializer without the ref (the matchers work)' do
    expect('{ id: user.id, name: user.display_name }').to match(hand_built_person)
    expect('{ id: ticket.creator_id, name: ticket.creator&.display_name }').to match(hand_built_person)
    expect('creator: { id: session.creator_id, name: session.creator&.display_name }').to match(hand_built_person)
    expect('{ display_name: participant.display_name }').not_to match(hand_built_person)
    expect('Tickets::Serializer.new(current_user: current_user)').to match(shared_serializer_call)
    expect("Notifications::Serializer.rows(page.rows, viewer: current_user,\n bundles: page.bundles)")
      .to match(shared_serializer_call)
    expect('Notifications::Serializer.row(notification, viewer: current_user)').to match(shared_serializer_call)
    expect('paged.map { |s| TimeSessions::Serializer.row(s) }').to match(shared_serializer_call)
  end
end
