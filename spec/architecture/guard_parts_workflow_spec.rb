# frozen_string_literal: true

require 'rails_helper'
require 'yaml'

# What: the shape of the CI job that runs the guard list in parts.
# Why:  Branch protection requires ONE status, `guards`. Since the list runs as
#       the jobs of a matrix, that status is a job of its own which only reports
#       the others. Three ways it could say green after checking less:
#       * a part number named twice in the matrix: the part it stands in for
#         never runs, and no job is red;
#       * the reporting job skipped because a part failed: GitHub counts a
#         skipped job as passed where a status is required;
#       * the reporting job content with anything but success: a cancelled part
#         checked nothing.
#       And one way it could check nothing at all: a workflow GitHub refuses to
#       read starts no job (the expression in the step of the list, below).
#       Lalabase::GuardParts holds the other half: the parts together are the
#       whole list (spec/lib/lalabase/guard_parts_spec.rb).
RSpec.describe 'The guard list in parts' do
  let(:workflow) { YAML.safe_load_file(Rails.root.join(Lalabase::CiGuardList::WORKFLOW), aliases: true) }
  let(:parts) { workflow.fetch('jobs').fetch('specs') }
  let(:status) { workflow.fetch('jobs').fetch('guards') }
  let(:list_step) { parts.fetch('steps').find { |step| step['run'].to_s.lstrip.start_with?('script/guards') } }
  let(:step) { list_step.fetch('run') }

  it 'numbers the parts 1 to N, each once' do
    numbers = parts.fetch('strategy').fetch('matrix').fetch('part')

    expect(numbers).to eq((1..numbers.size).to_a)
    expect(numbers.size).to be >= 2
  end

  it 'hands each job its own number and the number of jobs, not a typed total' do
    expect(list_step.fetch('env')).to include('PART' => '${{ matrix.part }}', 'PARTS' => '${{ strategy.job-total }}')
    expect(step).to include('--shard "$PART/$PARTS"')
  end

  # GitHub reads a `run` that holds an expression as one expression, and refuses
  # the whole workflow when it is longer than 21000 characters: "Exceeded max
  # expression length", and not one job starts. The first cut of the matrix put
  # the part number into this step that way, and the list is twice that long.
  it 'keeps every expression out of the step that holds the list' do
    expect(step).not_to include('${{')
  end

  it 'has no step with an expression that GitHub would refuse for its length' do
    runs = workflow.fetch('jobs').values.flat_map { |job| job['steps'] || [] }.filter_map { |step| step['run'] }

    expect(runs.select { |run| run.include?('${{') && run.size > 21_000 }).to be_empty
  end

  it 'hands the list to the script in that same step' do
    expect(step.scan(%r{spec/[A-Za-z0-9_/.-]+})).to include('spec/architecture/', 'spec/lib/lalabase/guard_parts_spec.rb')
  end

  it 'lets every part run to its end' do
    expect(parts.fetch('strategy').fetch('fail-fast')).to be(false)
  end

  it 'reports the parts through a job that always runs' do
    expect(status.fetch('needs')).to eq('specs')
    expect(status.fetch('if')).to eq('always()')
  end

  it 'is green for success and for nothing else' do
    runs = status.fetch('steps').filter_map { |step| step['run'] }

    expect(runs).to eq(['test "${{ needs.specs.result }}" = "success"'])
  end

  it 'keeps the name branch protection requires' do
    expect(status).not_to have_key('name')
    expect(workflow.fetch('jobs').keys).to include('guards')
  end
end
