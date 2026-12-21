require_relative '../test_helper'
require 'timeout'

# Timeout interrupt coverage for the native Linalg extension (issue #268).
# The long eigen, SVD, and sparse_gram loops check for pending interrupts, so
# Timeout.timeout can cut a running computation short. Tests skip unless the
# native backend is active; the pure Ruby backend runs inside the VM and is
# interruptible without these checks. Each interrupt test also bounds how
# long the call may take: assert_raises alone passes vacuously when the C-side
# checkpoints regress, because the computation then runs to completion and a
# late Timeout::Error can still be delivered inside the Timeout.timeout block.
class LinalgInterruptTest < Minitest::Test
  PROC_STATUS = '/proc/self/status'.freeze
  EIGEN_TIMEOUT_SECONDS = 0.2
  SVD_TIMEOUT_SECONDS = 0.2
  GRAM_TIMEOUT_SECONDS = 0.2
  # Upper bounds, in seconds, for how long an interrupted call may take.
  # Issue #268's acceptance criterion is that an interrupted call returns
  # well before the un-interrupted one would. Each bound sits in the measured
  # gap between where interrupts land on the development machine (~0.2-0.9 s)
  # and where the full computations finish (~3 s for sparse_gram, ~8 s for
  # symmetric_eigen, ~9 s for svd). The sparse_gram bound is issue #268's own
  # 1.5 s figure for the reference machine.
  EIGEN_INTERRUPT_BOUND_SECONDS = 2.0
  SVD_INTERRUPT_BOUND_SECONDS = 3.0
  GRAM_INTERRUPT_BOUND_SECONDS = 1.5
  MEMORY_SVD_CALLS = 25
  MEMORY_SVD_TIMEOUT_SECONDS = 0.01
  MEMORY_GROWTH_LIMIT_KILOBYTES = 50 * 1024

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  def test_timeout_interrupts_symmetric_eigen
    matrix = symmetric_matrix(2000, 99)

    assert_interrupted_within(EIGEN_INTERRUPT_BOUND_SECONDS) do
      Timeout.timeout(EIGEN_TIMEOUT_SECONDS) { matrix.symmetric_eigen }
    end
  end

  def test_timeout_interrupts_svd
    matrix = random_matrix(800, 600, 7)

    assert_interrupted_within(SVD_INTERRUPT_BOUND_SECONDS) do
      Timeout.timeout(SVD_TIMEOUT_SECONDS) { matrix.svd }
    end
  end

  # Issue #268 sized this at 6000 documents x 300 terms (~2.6 s, ~330 MB on
  # the reference machine). An earlier reduction to 4000 x 200 left only
  # ~0.44 s of computation against the 0.2 s timeout: the watcher thread has
  # to reacquire the GVL to raise, which under load can lag the deadline by
  # hundreds of milliseconds, so the computation could finish before
  # Timeout::Error was delivered and the test failed intermittently under
  # full-suite load. At this size the computation runs ~2.3 s locally and the
  # interrupt lands at ~0.3-0.5 s, so the test finishes in about half a
  # second with seconds of margin. A computation that runs to completion
  # means the interrupt failed to land. That is the regression this test
  # exists to catch; the elapsed bound is issue #268's own 1.5 s figure, so
  # a build that runs the computation to completion fails the test even when
  # a late Timeout::Error still lands inside the block.
  def test_timeout_interrupts_sparse_gram
    indices, values = sparse_documents(6000, 300, 1000, 5)

    assert_interrupted_within(GRAM_INTERRUPT_BOUND_SECONDS) do
      Timeout.timeout(GRAM_TIMEOUT_SECONDS) do
        Classifier::Linalg::Matrix.sparse_gram(indices, values)
      end
    end
  end

  # The svd computation must run much longer than the timeout so every call
  # is cut short: a short run can finish before the timeout is delivered,
  # which would let the loop pass without proving an interrupted call
  # released its memory. 600x450 takes ~2.1 s against the 0.01 s timeout;
  # 25 calls exceed the growth limit below if per-call cleanup ever stops
  # running.
  def test_repeated_interrupted_svd_releases_memory
    skip "#{PROC_STATUS} is not available" unless File.exist?(PROC_STATUS)

    matrix = random_matrix(600, 450, 11)
    # One unmeasured call first so the allocator arena is warm; measuring
    # from a cold heap would fold heap initialization into the growth.
    assert_raises(Timeout::Error) do
      Timeout.timeout(MEMORY_SVD_TIMEOUT_SECONDS) { matrix.svd }
    end

    before = resident_kilobytes

    MEMORY_SVD_CALLS.times do
      assert_raises(Timeout::Error) do
        Timeout.timeout(MEMORY_SVD_TIMEOUT_SECONDS) { matrix.svd }
      end
    end
    growth = resident_kilobytes - before

    assert_operator growth, :<, MEMORY_GROWTH_LIMIT_KILOBYTES,
                    "resident memory grew by #{growth} KB over #{MEMORY_SVD_CALLS} interrupted svd calls"
  end

  private

  # Asserts the yielded computation raises Timeout::Error and returns within
  # bound_seconds. The elapsed bound is what makes these tests a real guard
  # for the C-side interrupt checkpoints: when the checkpoints regress, the
  # computation runs to completion, and a late Timeout::Error can still be
  # delivered inside the Timeout.timeout block (for example, when the native
  # call returns and the pending exception is picked up), so assert_raises
  # alone would pass vacuously. An interrupted call returns in a fraction of
  # the full computation time; a regressed build takes the full time instead.
  def assert_interrupted_within(bound_seconds, &)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    assert_raises(Timeout::Error, &)
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_operator elapsed, :<, bound_seconds,
                    "interrupted call took #{elapsed.round(2)}s (bound #{bound_seconds}s): " \
                    'the computation ran to completion instead of being cut short, ' \
                    'so the C-side interrupt checkpoints may have regressed'
  end

  def symmetric_matrix(size, seed)
    random = Random.new(seed)
    rows = Array.new(size) { Array.new(size, 0.0) }
    size.times do |i|
      i.upto(size - 1) do |j|
        value = random.rand
        rows[i][j] = value
        rows[j][i] = value
      end
    end
    Classifier::Linalg::Matrix.alloc(*rows)
  end

  def random_matrix(rows, columns, seed)
    random = Random.new(seed)
    Classifier::Linalg::Matrix.alloc(*Array.new(rows) { Array.new(columns) { random.rand } })
  end

  def sparse_documents(documents, terms_per_document, vocabulary, seed)
    random = Random.new(seed)
    indices = Array.new(documents) { Array.new(terms_per_document) { random.rand(vocabulary) } }
    values = Array.new(documents) { Array.new(terms_per_document, 1.0) }
    [indices, values]
  end

  def resident_kilobytes
    GC.start
    File.read(PROC_STATUS)[/^VmRSS:\s+(\d+)/, 1].to_i
  end
end
