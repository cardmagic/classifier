require_relative '../test_helper'
require 'rbconfig'
require 'rbconfig/sizeof'
require 'tempfile'

# Regression tests for two crashes in the native extension that a sanitizer and
# fuzzing run found. Before the fixes, each case wrote past the end of a heap
# buffer or read through a NULL pointer, so the Ruby process crashed. Every case
# runs in a child Ruby, so a regression fails the test instead of crashing the
# test run.
class LinalgCrashRegressionTest < Minitest::Test
  LIB_DIR = File.expand_path('../../lib', __dir__)
  PROCESS_DEADLINE = 30.0 # seconds before the child process is killed
  SIZE_T_BITS = RbConfig::SIZEOF['size_t'] * 8

  # Matrix#* used to allocate rows * cols doubles for the result. When that
  # product overflowed size_t, the buffer was too small and the multiply wrote
  # past its end.
  MULTIPLY_PROGRAM = <<~RUBY.freeze
    require 'classifier'
    half_width = 2**(#{SIZE_T_BITS} / 2)
    tall = Classifier::Linalg::Matrix.zeros(half_width, 0)
    wide = Classifier::Linalg::Matrix.zeros(0, half_width)
    begin
      tall * wide
      puts 'RESULT no error'
    rescue ArgumentError => e
      puts "RESULT ArgumentError \#{e.message}"
    end
  RUBY

  # A Vector whose allocation fails stays reachable through ObjectSpace with no
  # data. Calling a method on it used to read through a NULL pointer.
  UNINITIALIZED_PROGRAM = <<~RUBY.freeze
    require 'classifier'
    GC.disable
    vector = Classifier::Linalg::Vector
    before = ObjectSpace.each_object(vector).to_a
    begin
      vector.alloc(2**(#{SIZE_T_BITS} - 2))
    rescue ArgumentError
      nil
    end
    left = ObjectSpace.each_object(vector).to_a - before
    messages = left.map do |object|
      object.size
      'no error'
    rescue TypeError => e
      e.message
    end
    puts "RESULT \#{messages.uniq.sort.join('|')}"
  RUBY

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  def test_multiply_whose_result_size_overflows_raises_argument_error
    assert_equal "ArgumentError Matrix dimensions are too large: #{2**(SIZE_T_BITS / 2)} x #{2**(SIZE_T_BITS / 2)}",
                 run_child(MULTIPLY_PROGRAM)
  end

  def test_vector_left_by_a_failed_allocation_raises_type_error
    assert_equal 'uninitialized Classifier::Linalg::Vector', run_child(UNINITIALIZED_PROGRAM)
  end

  private

  # Runs program in a child Ruby and returns the text after RESULT. The child is
  # killed with SIGKILL if it is still running at PROCESS_DEADLINE.
  def run_child(program)
    status, text = spawn_child(program)

    refute_nil status, "child Ruby did not finish in #{PROCESS_DEADLINE} s and was killed"
    assert_predicate status, :success?, "child Ruby failed (#{status.inspect}):\n#{text}"
    result = text[/^RESULT (.*)$/, 1]

    refute_nil result, "child Ruby printed no result:\n#{text}"
    result
  end

  def spawn_child(program)
    env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => nil }
    Tempfile.create('linalg-crash-regression') do |output|
      pid = Process.spawn(env, RbConfig.ruby, '-I', LIB_DIR, '-e', program,
                          out: output.path, err: output.path)
      [wait_or_kill(pid), File.read(output.path)]
    end
  end

  def wait_or_kill(pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + PROCESS_DEADLINE
    loop do
      _, status = Process.wait2(pid, Process::WNOHANG)
      return status if status

      break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.05
    end
    Process.kill(:KILL, pid)
    Process.wait(pid)
    nil
  end
end
