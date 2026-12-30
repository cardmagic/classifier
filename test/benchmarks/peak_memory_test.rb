require 'minitest/autorun'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require_relative '../../benchmarks/lib/g4/peak_memory'

class PeakMemoryTest < Minitest::Test
  LIBRARY = File.expand_path('../../benchmarks/lib/g4', __dir__)
  MEASURE_ALLOCATION = "puts JSON.generate(G4::PeakMemory.new.measure { 'x' * 50_000_000 })".freeze

  def test_resets_the_peak_and_reports_the_peak_while_the_block_runs
    Dir.mktmpdir do |dir|
      write_status(dir, peak_kilobytes: 9000, current_kilobytes: 1000)
      File.write(File.join(dir, 'clear_refs'), '')

      result = G4::PeakMemory.new(proc_dir: dir).measure do
        assert_equal '5', File.read(File.join(dir, 'clear_refs'))
        write_status(dir, peak_kilobytes: 4000, current_kilobytes: 2000)
      end

      assert_equal({ start_rss_bytes: 1000 * 1024, peak_rss_bytes: 4000 * 1024, peak_rss_since: 'training_start' },
                   result)
    end
  end

  def test_reports_the_process_peak_when_the_peak_cannot_be_reset
    Dir.mktmpdir do |dir|
      write_status(dir, peak_kilobytes: 9000, current_kilobytes: 1000)
      Dir.mkdir(File.join(dir, 'clear_refs'))

      result = G4::PeakMemory.new(proc_dir: dir).measure { nil }

      assert_equal({ start_rss_bytes: 1000 * 1024, peak_rss_bytes: 9000 * 1024, peak_rss_since: 'process_start' },
                   result)
    end
  end

  def test_runs_the_block_and_reports_nothing_without_a_status_file
    Dir.mktmpdir do |dir|
      runs = 0

      result = G4::PeakMemory.new(proc_dir: dir).measure { runs += 1 }

      assert_equal 1, runs
      assert_equal({ start_rss_bytes: nil, peak_rss_bytes: nil, peak_rss_since: nil }, result)
    end
  end

  # Runs in a new process. In this one, the string could use memory that other
  # tests released, and then the peak would not grow.
  def test_measures_an_allocation_on_linux
    skip 'Peak RSS needs Linux /proc' unless File.readable?('/proc/self/status')

    output, errors, status = Open3.capture3(RbConfig.ruby, '-I', LIBRARY, '-rjson', '-rpeak_memory', '-e', MEASURE_ALLOCATION)

    assert_predicate status, :success?, errors
    result = JSON.parse(output, symbolize_names: true)

    # Hosts that forbid writing clear_refs fall back to the process peak,
    # which still covers the allocation.
    assert_includes %w[training_start process_start], result[:peak_rss_since]
    assert_operator result[:peak_rss_bytes], :>=, result[:start_rss_bytes] + 40_000_000
  end

  private

  def write_status(dir, peak_kilobytes:, current_kilobytes:)
    File.write(File.join(dir, 'status'),
               "Name:\truby\nVmHWM:\t    #{peak_kilobytes} kB\nVmRSS:\t    #{current_kilobytes} kB\n")
  end
end
