require_relative '../test_helper'
require 'timeout'

# Timeout interrupt coverage for the native Linalg extension (issue #268).
# The long eigen, SVD, and sparse_gram loops check for pending interrupts, so
# Timeout.timeout can cut a running computation short. Tests skip unless the
# native backend is active; the pure Ruby backend runs inside the VM and is
# interruptible without these checks.
class LinalgInterruptTest < Minitest::Test
  PROC_STATUS = '/proc/self/status'.freeze
  EIGEN_TIMEOUT_SECONDS = 0.2
  SVD_TIMEOUT_SECONDS = 0.2
  GRAM_TIMEOUT_SECONDS = 0.2
  MEMORY_SVD_CALLS = 25
  MEMORY_SVD_TIMEOUT_SECONDS = 0.01
  MEMORY_GROWTH_LIMIT_KILOBYTES = 50 * 1024

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  def test_timeout_interrupts_symmetric_eigen
    matrix = symmetric_matrix(2000, 99)

    assert_raises(Timeout::Error) do
      Timeout.timeout(EIGEN_TIMEOUT_SECONDS) { matrix.symmetric_eigen }
    end
  end

  def test_timeout_interrupts_svd
    matrix = random_matrix(800, 600, 7)

    assert_raises(Timeout::Error) do
      Timeout.timeout(SVD_TIMEOUT_SECONDS) { matrix.svd }
    end
  end

  # Issue #268 sized this at 6000 documents x 300 terms (~2.6 s, ~330 MB on
  # the reference machine). Scaled down to stay under 5 s on slower CI runners,
  # as the issue allows.
  def test_timeout_interrupts_sparse_gram
    indices, values = sparse_documents(4000, 200, 1000, 5)

    assert_raises(Timeout::Error) do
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
