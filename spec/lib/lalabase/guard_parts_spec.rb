# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require_relative '../../../lib/lalabase/ci_guard_list'
require_relative '../../../lib/lalabase/guard_parts'

# What: the split of the CI guard list into parts that run side by side, and
#       script/guards, which runs one part.
# Why:  The list ran in one process for close to an hour. Split over the jobs of
#       a matrix and over processes inside each job, a file that lands in no
#       part runs nowhere, and every job is green all the same. So the split
#       may only decide WHERE a file runs, whatever the timings say.
RSpec.describe Lalabase::GuardParts, :ci_guard do
  let(:root) { File.expand_path('../../..', __dir__) }
  let(:files) { described_class.files(root, Lalabase::CiGuardList.rspec_paths(root)) }
  let(:weights) { described_class.weights(root, files) }

  describe 'the list of the job' do
    it 'stands for the spec files below its folders, each once' do
      expect(files).to include('spec/architecture/ci_guard_list_spec.rb', 'spec/lib/lalabase/guard_parts_spec.rb')
      expect(files).to eq(files.uniq.sort)
      expect(files.reject { |file| File.file?(File.join(root, file)) }).to be_empty
    end

    it 'lands in the parts whole, every file in exactly one, for any number of parts' do
      [1, 2, 3, 6, 7, 16].each do |parts|
        split = described_class.split(weights, parts)

        expect(split.size).to eq(parts)
        expect(split.flatten.sort).to eq(files), "#{parts} parts lose or repeat a file"
      end
    end

    it 'stays whole when a part is split again into the processes of one job' do
      twice = described_class.split(weights, 6).flat_map do |part|
        described_class.split(weights.slice(*part), 3)
      end

      expect(twice.size).to eq(18)
      expect(twice.flatten.sort).to eq(files)
    end
  end

  describe '.split' do
    let(:sample) { { 'spec/a_spec.rb' => 9.0, 'spec/b_spec.rb' => 5.0, 'spec/c_spec.rb' => 4.0, 'spec/d_spec.rb' => 1.0, 'spec/e_spec.rb' => 1.0 } }

    it 'is the same on every machine, whatever order the files come in' do
      expect(described_class.split(sample.to_a.reverse.to_h, 2)).to eq(described_class.split(sample, 2))
      expect(described_class.split(sample.to_a.shuffle(random: Random.new(7)).to_h, 3)).to eq(described_class.split(sample, 3))
    end

    it 'fills the lightest part first, the heaviest file first' do
      expect(described_class.split(sample, 2)).to eq([%w[spec/a_spec.rb spec/d_spec.rb], %w[spec/b_spec.rb spec/c_spec.rb spec/e_spec.rb]])
    end

    it 'keeps the parts of the real list about equally heavy' do
      loads = described_class.split(weights, 6).map { |part| weights.values_at(*part).sum }

      expect(loads.max - loads.min).to be <= weights.values.max
    end

    it 'needs no timings: equal weights give parts of equal size' do
      equal = files.zip([1.0] * files.size).to_h # no index_with: this spec loads no Rails
      sizes = described_class.split(equal, 6).map(&:size)

      expect(sizes.max - sizes.min).to be <= 1
    end

    it 'leaves a part empty rather than repeating a file' do
      expect(described_class.split({ 'spec/a_spec.rb' => 1.0 }, 3)).to eq([['spec/a_spec.rb'], [], []])
    end
  end

  describe '.weigh' do
    let(:recorded) do
      { 'spec/models/a_spec.rb' => 1.0, 'spec/models/b_spec.rb' => 3.0, 'spec/models/c_spec.rb' => 5.0,
        'spec/system/x_spec.rb' => 40.0, 'spec/system/y_spec.rb' => 60.0, 'spec/models/gone_spec.rb' => 500.0 }
    end

    it 'counts a file the timings do not know with the median of its kind' do
      weighed = described_class.weigh(%w[spec/models/a_spec.rb spec/models/new_spec.rb spec/system/new_spec.rb], recorded)

      expect(weighed).to eq('spec/models/a_spec.rb' => 1.0, 'spec/models/new_spec.rb' => 5.0, 'spec/system/new_spec.rb' => 60.0)
    end

    it 'weighs the files it is handed and no other: a stale line adds no file' do
      expect(described_class.weigh(['spec/models/a_spec.rb'], recorded).keys).to eq(['spec/models/a_spec.rb'])
    end

    it 'weighs every file alike when there are no timings at all' do
      expect(described_class.weigh(%w[spec/models/a_spec.rb spec/system/x_spec.rb], {}).values).to eq([1.0, 1.0])
    end
  end

  describe 'the timings on file' do
    it 'are read as seconds per path, comments left out' do
      timings = described_class.timings(root)

      expect(timings).not_to be_empty
      expect(timings.keys).to all(match(%r{\Aspec/\S+_spec\.rb\z}))
      expect(timings.values).to all(be >= 0)
    end

    it 'are written as they are read' do
      seconds = { 'spec/system/x_spec.rb' => 41.26, 'spec/models/a_spec.rb' => 0.04 }
      text = described_class.timings_text(seconds)

      expect(text.lines.reject { |line| line.start_with?('#') }).to eq(["0.0 spec/models/a_spec.rb\n", "41.3 spec/system/x_spec.rb\n"])
    end
  end

  describe '.seconds_from' do
    it 'adds up the examples of a file, by the file that runs them' do
      results = [{ 'examples' => [{ 'id' => './spec/models/a_spec.rb[1:1]', 'file_path' => './spec/models/a_spec.rb', 'run_time' => 0.5 },
                                  { 'id' => './spec/models/a_spec.rb[1:2:1]', 'file_path' => './spec/support/shared.rb', 'run_time' => 0.25 }] },
                 { 'examples' => [{ 'id' => './spec/system/x_spec.rb[1:1]', 'run_time' => 12.0 }] },
                 { 'version' => '3.13' }]

      expect(described_class.seconds_from(results)).to eq('spec/models/a_spec.rb' => 0.75, 'spec/system/x_spec.rb' => 12.0)
    end
  end

  describe 'script/guards' do
    # What the script prints, and how it ended. Its warnings are left out: started
    # from inside a bundle, Ruby warns about constants Bundler defines again.
    def guards(*args)
      output, _warnings, status = Open3.capture3(File.join(root, 'script/guards'), *args)
      [output, status]
    end

    it 'lists the parts of a shard so that together they are the list, each file once' do
      listed = (1..4).flat_map do |part|
        output, status = guards('--list', '--shard', "#{part}/4")
        expect(status).to be_success, output
        output.lines(chomp: true)
      end

      expect(listed.sort).to eq(files)
    end

    it 'takes paths on the command line instead of the list, as the CI step hands them over' do
      output, status = guards('--list', '--shard', '1/1', 'spec/lib/lalabase/demo', 'spec/lib/lalabase/guard_parts_spec.rb')

      expect(status).to be_success, output
      expect(output.lines(chomp: true)).to eq(described_class.files(root, ['spec/lib/lalabase/demo']) + ['spec/lib/lalabase/guard_parts_spec.rb'])
    end

    it 'refuses a part that does not exist instead of running nothing' do
      ['7/6', '0/6', '2', 'a/b'].each do |shard|
        output, status = guards('--list', '--shard', shard)

        expect(status).not_to be_success, "--shard #{shard} was taken: #{output}"
      end
    end

    it 'still prints the paths of the workflow when asked for the list alone' do
      output, status = guards('--list')

      expect(status).to be_success, output
      expect(output.lines(chomp: true)).to eq(Lalabase::CiGuardList.rspec_paths(root))
    end
  end
end
