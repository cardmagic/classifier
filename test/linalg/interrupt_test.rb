require_relative '../test_helper'
require 'timeout'

# Timeout interrupt coverage for the native Linalg extension (issue #268).
# The long eigen, SVD, and sparse_gram loops check for pending interrupts, so
# Timeout.timeout can cut a running computation short. Tests skip unless the
# native backend is active; the pure Ruby backend runs inside the VM and is
# interruptible without these checks. Each interrupt test also proves the
# computation was actually cut short: assert_raises alone passes vacuously when
# the C-side checkpoints regress, because the computation then runs to
# completion and a late Timeout::Error can still be delivered inside the
# Timeout.timeout block. To catch that, each test first measures how long the
# computation takes on this machine when it runs to completion, then asserts
# the interrupted call returns in a fraction of that measured time, so the
# bound tracks the runner instead of being pinned to one reference machine.
class LinalgInterruptTest < Minitest::Test
  PROC_STATUS = '/proc/self/status'.freeze
  EIGEN_TIMEOUT_SECONDS = 0.2
  SVD_TIMEOUT_SECONDS = 0.2
  GRAM_TIMEOUT_SECONDS = 0.2
  # Fraction of the locally-measured full-computation time that an interrupted
  # call must stay under. Issue #268's acceptance criterion is that an
  # interrupted call returns well before the un-interrupted one would.
  # Deriving the bound from a full run measured on the same machine keeps it
  # robust on slower or faster runners instead of pinning it to one reference
  # machine: a regressed build takes the full computation time, which stays
  # above this fraction of a comparable full run (two full runs of the same
  # computation take about the same time), while a correct build returns near
  # the (fixed) timeout plus watcher latency regardless of runner speed.
  INTERRUPT_BOUND_FRACTION = 0.5
  LONGEST_BLOCK_FRACTION = 0.1
  LONGEST_BLOCK_FLOOR_SECONDS = 0.2
  MEMORY_SVD_CALLS = 25
  MEMORY_SVD_TIMEOUT_SECONDS = 0.01
  MEMORY_GROWTH_LIMIT_KILOBYTES = 50 * 1024

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  def test_timeout_interrupts_symmetric_eigen
    matrix = symmetric_matrix(2000, 99)

    assert_interrupted_before_completion(EIGEN_TIMEOUT_SECONDS) do
      matrix.symmetric_eigen
    end
  end

  def test_symmetric_eigen_lets_other_threads_run_in_every_phase
    matrix = symmetric_matrix(2000, 99)
    GC.start
    ready = Queue.new
    finished = false
    longest_block = 0.0

    watcher = Thread.new do
      last = process_seconds
      ready << true
      until finished
        sleep 0.001
        now = process_seconds
        longest_block = [longest_block, now - last].max
        last = now
      end
    end
    ready.pop
    started = process_seconds
    matrix.symmetric_eigen
    full_seconds = process_seconds - started
    finished = true
    watcher.join

    assert_operator longest_block, :<, [full_seconds * LONGEST_BLOCK_FRACTION, LONGEST_BLOCK_FLOOR_SECONDS].max
  end

  def test_timeout_interrupts_svd
    matrix = random_matrix(800, 600, 7)

    assert_interrupted_before_completion(SVD_TIMEOUT_SECONDS) do
      matrix.svd
    end
  end

  # Issue #268 sized this at 6000 documents x 300 terms (~2.6 s, ~330 MB on
  # the reference machine). An earlier reduction to 4000 x 200 left only
  # ~0.44 s of computation against the 0.2 s timeout: the watcher thread has
  # to reacquire the GVL to raise, which under load can lag the deadline by
  # hundreds of milliseconds, so the computation could finish before
  # Timeout::Error was delivered and the test failed intermittently under
  # full-suite load. At this size the computation runs ~2.3 s locally and the
  # interrupt lands at ~0.3-0.5 s, so the interrupted call finishes in about
  # half a second with seconds of margin. A computation that runs to completion
  # means the interrupt failed to land; the measured-full-run bound catches
  # that (see assert_interrupted_before_completion).
  def test_timeout_interrupts_sparse_gram
    indices, values = sparse_documents(6000, 300, 1000, 5)

    assert_interrupted_before_completion(GRAM_TIMEOUT_SECONDS) do
      Classifier::Linalg::Matrix.sparse_gram(indices, values)
    end
  end

  # The svd computation must run much longer than the timeout so every call
  # is cut short: a short run can finish before the timeout is delivered,
  # which would let the loop pass without proving an interrupted call
  # released its memory. 600x450 takes ~2.1 s against the 0.01 s timeout;
  # 25 calls exceed the growth limit below if per-call cleanup ever stops
  # running. Each loop call is also held to the same measured-full-run timing
  # bound as the single-shot tests: when the C-side checkpoints regress, the
  # calls run to completion, a late Timeout::Error can still satisfy
  # assert_raises, and per-completed-call cleanup keeps the growth bound
  # passing too, so only the timing bound fails.
  def test_repeated_interrupted_svd_releases_memory
    skip "#{PROC_STATUS} is not available" unless File.exist?(PROC_STATUS)

    matrix = random_matrix(600, 450, 11)
    # One unmeasured call first so the allocator arena is warm; measuring
    # from a cold heap would fold heap initialization into the growth.
    assert_raises(Timeout::Error) do
      Timeout.timeout(MEMORY_SVD_TIMEOUT_SECONDS) { matrix.svd }
    end

    # Measure the local full-run time once; every loop call below must return
    # in a fraction of it, so a call that runs to completion fails the test
    # even when its late Timeout::Error satisfies assert_raises.
    full_seconds = measure_full_run_seconds { matrix.svd }

    before = resident_kilobytes

    MEMORY_SVD_CALLS.times do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_raises(Timeout::Error) do
        Timeout.timeout(MEMORY_SVD_TIMEOUT_SECONDS) { matrix.svd }
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_interrupted_within(elapsed, full_seconds)
    end
    skip 'AddressSanitizer keeps freed memory' if ENV['CLASSIFIER_SANITIZE']

    growth = resident_kilobytes - before

    assert_operator growth, :<, MEMORY_GROWTH_LIMIT_KILOBYTES,
                    "resident memory grew by #{growth} KB over #{MEMORY_SVD_CALLS} interrupted svd calls"
  end

  private

  def process_seconds
    Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  end

  # Asserts the yielded computation raises Timeout::Error and returns in well
  # under the time it takes to run to completion on this machine. The bound
  # and the reason it is needed are documented in assert_interrupted_within.
  def assert_interrupted_before_completion(timeout_seconds, &computation)
    full_seconds = measure_full_run_seconds(&computation)

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Timeout::Error) do
      Timeout.timeout(timeout_seconds) { computation.call }
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

    assert_interrupted_within(elapsed, full_seconds)
  end

  # Runs the computation once to completion and returns the seconds it took on
  # this machine, so timing bounds adapt to the runner instead of being pinned
  # to one reference machine.
  def measure_full_run_seconds(&computation)
    calibration_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    computation.call
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - calibration_started
  end

  # Asserts an interrupted call that took elapsed_seconds returned in under
  # INTERRUPT_BOUND_FRACTION of the locally-measured full-run time. This is
  # what makes the interrupt tests a real guard for the C-side interrupt
  # checkpoints: when the checkpoints regress, the computation runs to
  # completion, and a late Timeout::Error can still be delivered inside the
  # Timeout.timeout block (for example, when the native call returns and the
  # pending exception is picked up), so assert_raises alone would pass
  # vacuously. A regressed build takes the full computation time, which stays
  # above this fraction of the measured full time (two full runs of the same
  # computation take about the same time).
  def assert_interrupted_within(elapsed_seconds, full_seconds)
    bound_seconds = full_seconds * INTERRUPT_BOUND_FRACTION

    assert_operator elapsed_seconds, :<, bound_seconds,
                    "interrupted call took #{elapsed_seconds.round(2)}s (bound #{bound_seconds.round(2)}s = " \
                    "#{INTERRUPT_BOUND_FRACTION} of the #{full_seconds.round(2)}s full run on this " \
                    'machine): the computation ran to completion instead of being cut short, so the ' \
                    'C-side interrupt checkpoints may have regressed'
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
