# frozen_string_literal: true

module Lalabase
  # Splits the spec files of the CI guard job into parts that take about equally
  # long, so they can run side by side: as the jobs of the CI matrix
  # (script/guards --shard 2/6) and as processes on one machine (--jobs 4).
  #
  # The split only decides WHERE a file runs. Every file of the list lands in
  # exactly one part, whatever the timings say and however stale they are
  # (spec/lib/lalabase/guard_parts_spec.rb). Every machine computes the same
  # split from the same commit: the list, the files on disk and the timings are
  # all the input there is.
  # Plain Ruby: script/guards loads it without Rails.
  module GuardParts
    # Seconds per spec file from a recorded run, one "seconds path" per line.
    TIMINGS = 'spec/guard_timings.txt'

    HEADER = <<~TEXT
      # Seconds per spec file, recorded from a run of script/guards. Read by
      # Lalabase::GuardParts to split the list into parts of about equal run time.
      # A file missing here counts as the median of its kind; stale numbers only
      # make the parts less even. Written by `script/guards --timings`.
    TEXT

    # Browser specs take about thirty times as long per file as the rest, so a
    # file the timings do not know yet is counted with the median of its kind.
    BROWSER = %r{\Aspec/system/}

    # The spec files behind the paths of the list. A directory stands for every
    # *_spec.rb below it, as rspec reads it.
    def self.files(root, paths)
      paths.flat_map do |path|
        full = File.join(root, path)
        next [path] unless File.directory?(full)

        Dir[File.join(full, '**/*_spec.rb')].map { |file| file.delete_prefix("#{root}/") }
      end.uniq.sort
    end

    # Seconds for every file: recorded, or the median of its kind.
    def self.weights(root, files)
      weigh(files, timings(root))
    end

    def self.weigh(files, recorded)
      fallback = { true => median(recorded.select { |file, _| file.match?(BROWSER) }.values),
                   false => median(recorded.reject { |file, _| file.match?(BROWSER) }.values) }
      # zip, not index_with: this file runs without ActiveSupport.
      files.zip(files.map { |file| recorded.fetch(file) { fallback.fetch(file.match?(BROWSER)) } }).to_h
    end

    def self.timings(root)
      path = File.join(root, TIMINGS)
      return {} unless File.exist?(path)

      File.readlines(path, chomp: true).filter_map do |line|
        seconds, file = line.split(' ', 2)
        [file, Float(seconds)] if file && !line.start_with?('#')
      end.to_h
    end

    def self.median(values)
      values.empty? ? 1.0 : values.sort[values.size / 2]
    end

    # The heaviest file first, each into the part that is lightest so far. A tie
    # goes to the path and to the lower part, so the split is the same everywhere.
    def self.split(weights, parts)
      bins = Array.new(parts) { [] }
      load = Array.new(parts, 0.0)
      weights.sort_by { |file, weight| [-weight, file] }.each do |file, weight|
        lightest = load.each_with_index.min.last
        bins[lightest] << file
        load[lightest] += weight
      end
      bins.map(&:sort)
    end

    # Seconds per spec file out of the results rspec wrote (--format json): the
    # run times of a file's examples, added up. An example counts for the file
    # that runs it (its id), also when a shared group elsewhere defines it.
    def self.seconds_from(results)
      examples = results.flat_map { |result| result.fetch('examples', []) }
      examples.each_with_object(Hash.new(0.0)) do |example, seconds|
        file = example['id'].to_s[%r{\A(?:\./)?(spec/[^\[]+)}, 1]
        seconds[file] += example['run_time'].to_f if file
      end
    end

    # The timings file for these seconds, sorted by path.
    def self.timings_text(seconds)
      HEADER + seconds.sort.map { |file, value| format("%<seconds>.1f %<file>s\n", seconds: value, file: file) }.join
    end
  end
end
