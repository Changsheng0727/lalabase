# frozen_string_literal: true

require 'yaml'

module Lalabase
  # The spec files the CI guard job runs, read from .github/workflows/guards.yml.
  # One reader for the guard on that list (spec/architecture/ci_guard_list_spec.rb)
  # and for script/guards, which runs the same files on a contributor's machine.
  # In CI the workflow hands the list to script/guards itself, which splits it
  # over the jobs of the matrix (Lalabase::GuardParts).
  # Plain Ruby: script/guards loads it without Rails.
  module CiGuardList
    WORKFLOW = '.github/workflows/guards.yml'

    # The paths handed to the steps that run rspec: directly, or through
    # script/guards. Other steps legitimately name spec/javascript/*.test.js,
    # which node runs, not rspec.
    def self.rspec_paths(root)
      paths_in(YAML.safe_load_file(File.join(root, WORKFLOW), aliases: true))
    end

    # The same, for a workflow already read (a Hash).
    def self.paths_in(workflow)
      steps = workflow.fetch('jobs').values.flat_map { |job| job['steps'] || [] }
      steps.filter_map { |step| step['run'] }
           .select { |run| runs_rspec?(run) }
           .flat_map { |run| run.scan(%r{spec/[A-Za-z0-9_/.-]+}) }
           .uniq
    end

    def self.runs_rspec?(run)
      run.include?('bundle exec rspec') || run.lstrip.start_with?('script/guards')
    end
  end
end
