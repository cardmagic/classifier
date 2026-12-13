require_relative '../test_helper'
require 'rbconfig'
require 'rbconfig/sizeof'
require 'tempfile'

# A matrix with no columns (or no rows) holds no numbers, so work on it should
# take no time however long its other side is. The native transpose and
# multiply used to count through every row of an empty matrix, which took
# seconds for 2**32 rows and never finished for 2**61 rows in a build without
# -O3. An -O3 build removes those empty loops by itself, which hid the problem.
class LinalgEmptyMatrixTest < Minitest::Test
  LIB_DIR = File.expand_path('../../lib', __dir__)
  PROCESS_DEADLINE = 30.0 # seconds before the child process is killed
  SIZE_T_BITS = RbConfig::SIZEOF['size_t'] * 8

  HUGE_EMPTY_PROGRAM = <<~RUBY.freeze
    require 'classifier'
    matrix = Classifier::Linalg::Matrix
    rows = 2**(#{SIZE_T_BITS} - 3)
    tall = matrix.zeros(rows, 0)
    results = [
      tall.trans.size,
      (tall * matrix.zeros(0, 0)).size,
      tall.svd.map(&:size),
      matrix.zeros(0, rows).svd.map(&:size)
    ]
    puts "RESULT \#{results.inspect}"
  RUBY

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  def test_transpose_of_an_empty_matrix_keeps_its_shape
    assert_equal [0, 5], Classifier::Linalg::Matrix.zeros(5, 0).trans.size
    assert_equal [5, 0], Classifier::Linalg::Matrix.zeros(0, 5).trans.size
  end

  def test_multiply_with_no_shared_dimension_gives_zeros
    product = Classifier::Linalg::Matrix.zeros(3, 0) * Classifier::Linalg::Matrix.zeros(0, 4)

    assert_equal [[0.0] * 4] * 3, product.to_a
    assert_equal [0.0] * 3, (Classifier::Linalg::Matrix.zeros(3, 0) * Classifier::Linalg::Vector.alloc(0)).to_a
    assert_equal [0, 2], (Classifier::Linalg::Matrix.zeros(0, 3) * Classifier::Linalg::Matrix.zeros(3, 2)).size
  end

  def test_svd_of_an_empty_matrix
    u, v, s = Classifier::Linalg::Matrix.zeros(5, 0).svd

    assert_equal [5, 0], u.size
    assert_equal [0, 0], v.size
    assert_equal 0, s.size
  end

  def test_work_on_a_huge_empty_matrix_finishes_at_once
    rows = 2**(SIZE_T_BITS - 3)
    expected = [[0, rows], [rows, 0], [[rows, 0], [0, 0], 0], [[rows, 0], [0, 0], 0]].inspect

    assert_equal expected, run_child(HUGE_EMPTY_PROGRAM)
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
    Tempfile.create('linalg-empty-matrix') do |output|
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
