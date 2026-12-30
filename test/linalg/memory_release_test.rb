require_relative '../test_helper'
require 'rbconfig/sizeof'

class LinalgMemoryReleaseTest < Minitest::Test
  PROC_STATUS = '/proc/self/status'.freeze
  NUMBERS = Array.new(2000, 1.0).freeze
  NUMBERS_THEN_STRING = (NUMBERS + ['x']).freeze
  FLOAT_TYPE_MESSAGE = /\Ano implicit conversion (to float from string|of String into Float)\z/
  BATCH_SIZE_MESSAGE = 'Vector 20 size (199) must match matrix rows (200)'.freeze
  WARM_UP_CALLS = 2_000
  MEASURED_CALLS = 20_000
  SETTLING_ROUNDS = 2
  MEASURED_ROUNDS = 3
  GROWTH_LIMIT_KILOBYTES = 10 * 1024
  STRUCT_GROWTH_LIMIT_KILOBYTES = 1024
  SIZE_T_BITS = RbConfig::SIZEOF['size_t'] * 8
  OVERFLOWING_SIZE = 2**(SIZE_T_BITS - 2)

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  def test_vector_alloc_with_a_string_after_numbers_raises_type_error
    assert_raises_with_message(TypeError, FLOAT_TYPE_MESSAGE) { vector.alloc(NUMBERS_THEN_STRING) }
  end

  def test_matrix_alloc_with_a_string_after_numbers_raises_type_error
    assert_raises_with_message(TypeError, FLOAT_TYPE_MESSAGE) { matrix.alloc([NUMBERS_THEN_STRING]) }
  end

  def test_matrix_diag_with_a_string_after_numbers_raises_type_error
    assert_raises_with_message(TypeError, FLOAT_TYPE_MESSAGE) { matrix.diag(NUMBERS_THEN_STRING) }
  end

  def test_collect_returns_nil_when_the_block_breaks
    assert_nil(vector.alloc(NUMBERS).collect { |value| break if value.positive? })
  end

  def test_collect_raises_type_error_when_the_block_returns_a_string
    assert_raises_with_message(TypeError, FLOAT_TYPE_MESSAGE) { vector.alloc(NUMBERS).collect { 'x' } }
  end

  def test_batch_project_with_a_wrong_size_vector_last_raises_argument_error
    assert_raises_with_message(ArgumentError, BATCH_SIZE_MESSAGE) { batch_project_with_wrong_size_last }
  end

  def test_valid_input_returns_the_same_values
    assert_equal [1.0, 2.0], vector.alloc([1.0, 2.0]).to_a
    assert_equal [[1.0, 2.0], [3.0, 4.0]], matrix.alloc([[1, 2], [3, 4]]).to_a
    assert_equal [[1.0, 0.0], [0.0, 2.0]], matrix.diag([1.0, 2.0]).to_a
    assert_equal [2.0, 4.0], vector.alloc([1.0, 2.0]).collect { |value| value * 2 }.to_a
    assert_equal [[4.0, 6.0], [7.0, 10.0]], matrix.alloc([[1, 2], [3, 4]]).batch_project(projected_inputs).map(&:to_a)
  end

  def test_incremental_svd_update_with_a_lower_max_rank_keeps_the_leading_columns
    basis = matrix.alloc([[1.0, 0.0], [0.0, 1.0], [0.0, 0.0], [0.0, 0.0]])
    singular_values = vector.alloc([2.0, 1.0])
    new_document = vector.alloc([1.0, 1.0, 1.0, 1.0])
    full_u, full_values = basis.incremental_svd_update(singular_values, new_document, 10, 1e-10)
    truncated_u, truncated_values = basis.incremental_svd_update(singular_values, new_document, 2, 1e-10)

    assert_equal [4, 3], full_u.size
    assert_equal [4, 2], truncated_u.size
    assert_equal(full_u.to_a.map { |row| row.first(2) }, truncated_u.to_a)
    assert_equal full_values.to_a.first(2), truncated_values.to_a
  end

  def test_vector_alloc_with_a_string_releases_memory
    assert_memory_released { rescue_error(TypeError) { vector.alloc(NUMBERS_THEN_STRING) } }
  end

  def test_matrix_alloc_with_a_string_releases_memory
    assert_memory_released { rescue_error(TypeError) { matrix.alloc([NUMBERS_THEN_STRING]) } }
  end

  def test_matrix_diag_with_a_string_releases_memory
    assert_memory_released { rescue_error(TypeError) { matrix.diag(NUMBERS_THEN_STRING) } }
  end

  def test_collect_with_break_releases_memory
    numbers = vector.alloc(NUMBERS)

    assert_memory_released { numbers.collect { |value| break if value.positive? } }
  end

  def test_collect_with_a_string_result_releases_memory
    numbers = vector.alloc(NUMBERS)

    assert_memory_released { rescue_error(TypeError) { numbers.collect { 'x' } } }
  end

  def test_batch_project_with_a_wrong_size_vector_releases_memory
    assert_memory_released { rescue_error(ArgumentError) { batch_project_with_wrong_size_last } }
  end

  def test_vector_alloc_with_an_overflowing_size_releases_memory
    assert_memory_released(calls: 200_000, limit_kilobytes: STRUCT_GROWTH_LIMIT_KILOBYTES) do
      rescue_error(ArgumentError) { vector.alloc(OVERFLOWING_SIZE) }
    end
  end

  private

  def vector
    Classifier::Linalg::Vector
  end

  def matrix
    Classifier::Linalg::Matrix
  end

  def projected_inputs
    [vector.alloc([1.0, 1.0]), vector.alloc([1.0, 2.0])]
  end

  def batch_project_with_wrong_size_last
    @basis ||= matrix.zeros(200, 4)
    @good_vector ||= vector.alloc(NUMBERS.first(200))
    @wrong_size_vector ||= vector.alloc(NUMBERS.first(199))
    @basis.batch_project(Array.new(20, @good_vector) + [@wrong_size_vector])
  end

  def assert_raises_with_message(error_class, message, &)
    error = assert_raises(error_class, &)

    assert_operator message, :===, error.message
  end

  def rescue_error(error_class)
    yield
  rescue error_class
    nil
  end

  # The allocator and the garbage collector keep some freed memory, so the
  # first rounds can grow or shrink without a leak. Only the rounds after them
  # count, and the limit applies to their average growth.
  def assert_memory_released(calls: MEASURED_CALLS, limit_kilobytes: GROWTH_LIMIT_KILOBYTES, &call)
    skip_unless_resident_memory_readable
    (WARM_UP_CALLS + (SETTLING_ROUNDS * calls)).times(&call)
    before = resident_kilobytes
    (MEASURED_ROUNDS * calls).times(&call)
    growth = (resident_kilobytes - before) / MEASURED_ROUNDS

    assert_operator growth, :<, limit_kilobytes, "resident memory grew by #{growth} KB for each #{calls} calls"
  end

  def skip_unless_resident_memory_readable
    skip "#{PROC_STATUS} is not available" unless File.exist?(PROC_STATUS)
  end

  def resident_kilobytes
    GC.start
    File.read(PROC_STATUS)[/^VmRSS:\s+(\d+)/, 1].to_i
  end
end
