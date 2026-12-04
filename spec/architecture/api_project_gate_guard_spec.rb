# frozen_string_literal: true

require 'rails_helper'
require 'prism'

# What: on the token surfaces (the API controllers, the MCP seam and the tools of
#   Lalabase::Tools) nothing asks ProjectPolicy#show? to open a project.
# Why: a project opens there through the project gate, which asks the token's reach and
#   AccessCheck::ProjectAccessService.can_access_project? (Mcp::ToolCall#authorized_project,
#   Api::V1::ReadableProject, Meetings::Intake, Glossary::Lookup) and answers everything
#   else as not found. ProjectPolicy#show? is another rule: a role that reads every project
#   passes it where a grant shuts its holder out of this one, and its refusal is a 403,
#   which tells that the project exists. Until 2026-12-03 three REST doors asked it, and
#   one of them handed out the ticket fields of a project its caller was shut out of
#   (spec/requests/api/project_not_openable_spec.rb holds the behaviour; this holds the
#   next door to the same question).
# How: parsed with Prism, so a call split across lines is one call and a comment or a
#   string that quotes the form is none.
# ⚠️ A tripwire, not a proof. Seen: `authorize <...>project, :show?` (also authorize!),
#   and `.show?` on something that names ProjectPolicy or `policy(<...>project)`. Not seen:
#   a project held under another name (`authorize record, :show?`), a policy asked through
#   a variable, and a door that asks nothing at all. Those are for the reader of the diff
#   and for the request spec above, which a new door joins.
module ApiProjectGateGuard
  ROOTS = %w[app/controllers/api app/controllers/concerns/api app/services/mcp app/services/lalabase/tools].freeze
  AUTHORIZE = %i[authorize authorize!].freeze
  # The record handed to authorize: `project`, `@project`, `intake.project`, `context.project`.
  PROJECT_RECORD = /(?:\A|[.@])project\z/
  POLICY_RECEIVER = /ProjectPolicy\b|\bpolicy!?\([^)]*project\)/

  module_function

  def files
    ROOTS.flat_map { |root| Rails.root.glob("#{root}/**/*.rb") }
  end

  # => ["line: source", ...]
  def findings(source)
    calls(Prism.parse(source).value).filter_map do |node|
      next unless authorizes_project_show?(node) || asks_project_policy_show?(node)

      "#{node.location.start_line}: #{node.slice.lines.first.strip}"
    end
  end

  def calls(node, found = [])
    found << node if node.is_a?(Prism::CallNode)
    node.compact_child_nodes.each { |child| calls(child, found) }
    found
  end

  def authorizes_project_show?(node)
    return false unless AUTHORIZE.include?(node.name)

    arguments = node.arguments&.arguments.to_a
    query = arguments.index { |argument| argument.is_a?(Prism::SymbolNode) && argument.unescaped == 'show?' }
    return false unless query&.positive?
    # Another policy is another rule (ProjectRepositoryPolicy asks the code area).
    return false if arguments.any? { |argument| argument.is_a?(Prism::KeywordHashNode) && argument.slice.include?('policy_class') }

    arguments[query - 1].slice.match?(PROJECT_RECORD)
  end

  def asks_project_policy_show?(node)
    node.name == :show? && node.receiver&.slice.to_s.match?(POLICY_RECEIVER)
  end
end

RSpec.describe 'Project gate of the token surfaces' do
  it 'finds the files it reads' do
    expect(ApiProjectGateGuard.files.size).to be > 20
    expect(ApiProjectGateGuard.files.map { |file| file.relative_path_from(Rails.root).to_s })
      .to include('app/controllers/api/v1/tickets_controller.rb', 'app/services/lalabase/tools/create_meeting.rb')
  end

  it 'asks ProjectPolicy#show? nowhere on the token surfaces' do
    offenders = ApiProjectGateGuard.files.flat_map do |file|
      ApiProjectGateGuard.findings(file.read).map { |finding| "#{file.relative_path_from(Rails.root)}:#{finding}" }
    end

    expect(offenders).to be_empty, <<~MESSAGE
      A token surface opens a project through ProjectPolicy#show?:

        #{offenders.join("\n  ")}

      That rule is wider than the project gate and answers 403 for a project that
      exists. Open the project through Api::V1::ReadableProject#readable_project (REST)
      or let Mcp::ToolCall gate it (a project tool), then ask the policy of the record
      that is read or written.
    MESSAGE
  end

  describe 'the forms it knows' do
    let(:guard) { ApiProjectGateGuard }

    it 'sees authorize on a project, whatever names it' do
      expect(guard.findings('authorize project, :show?')).to eq(['1: authorize project, :show?'])
      expect(guard.findings('authorize @project, :show?').size).to eq(1)
      expect(guard.findings('authorize intake.project, :show?').size).to eq(1)
      expect(guard.findings('authorize!(context, context.project, :show?)').size).to eq(1)
      expect(guard.findings("authorize(\n  project,\n  :show?\n)").size).to eq(1)
    end

    it 'sees the policy asked by hand' do
      expect(guard.findings('ProjectPolicy.new(current_user, project).show?').size).to eq(1)
      expect(guard.findings('policy(project).show?').size).to eq(1)
      expect(guard.findings('Pundit.policy!(actor, context.project).show?').size).to eq(1)
    end

    it 'lets the policy of what is read or written pass' do
      expect(guard.findings('authorize ticket, :show?')).to be_empty
      expect(guard.findings('authorize project.tickets.build, :create?')).to be_empty
      expect(guard.findings('authorize meeting, :show?')).to be_empty
      expect(guard.findings('authorize project, :show?, policy_class: ProjectRepositoryPolicy')).to be_empty
      expect(guard.findings('ProjectPolicy.new(current_user, project).view_activities?')).to be_empty
    end

    it 'takes a comment or a string that quotes the form for none' do
      expect(guard.findings("# authorize project, :show?\nvalue = 'authorize project, :show?'")).to be_empty
    end
  end
end
