require_relative '../test_helper'
require 'rbconfig/sizeof'

class LinalgSizeValidationTest < Minitest::Test
  SIZE_T_BITS = RbConfig::SIZEOF['size_t'] * 8
  ZEROS_NEGATIVE = /\AMatrix\.zeros dimensions must be non-negative/
  ZEROS_TOO_LARGE = /\AMatrix\.zeros dimensions are too large/
  ALLOC_NEGATIVE = /\AVector\.alloc size must be non-negative/
  UPDATED_BASIS = [[2.0, 0.0, 1.0], [0.0, 1.0, 1.0], [0.0, 0.0, 1.0], [0.0, 0.0, 1.0]].freeze

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  def test_zeros_rejects_negative_dimensions
    assert_argument_error(ZEROS_NEGATIVE) { matrix.zeros(-1, 3) }
    assert_argument_error(ZEROS_NEGATIVE) { matrix.zeros(3, -1) }
    assert_argument_error(ZEROS_NEGATIVE) { matrix.zeros(-1, 0) }
    assert_argument_error(ZEROS_NEGATIVE) { matrix.zeros(0, -1) }
    assert_argument_error(ZEROS_NEGATIVE) { matrix.zeros(-1, -1) }
    assert_argument_error(ZEROS_NEGATIVE) { matrix.zeros(-1.5, 3) }
    assert_argument_error(ZEROS_NEGATIVE) { matrix.zeros(-(2**64), 0) }
  end

  def test_zeros_rejects_dimensions_whose_product_is_too_large
    half_width = 2**(SIZE_T_BITS / 2)

    assert_argument_error(ZEROS_TOO_LARGE) { matrix.zeros(half_width, half_width) }
    assert_argument_error(ZEROS_TOO_LARGE) { matrix.zeros((2**(SIZE_T_BITS - 1)) + 1, 2) }
    assert_argument_error(ZEROS_TOO_LARGE) { matrix.zeros(half_width / 2, half_width / 2) }
  end

  def test_zeros_keeps_range_error_for_a_dimension_that_does_not_fit_in_size_t
    [-> { matrix.zeros(2**SIZE_T_BITS, 1) }, -> { matrix.zeros(1, 2**SIZE_T_BITS) }].each do |call|
      error = assert_raises(RangeError, &call)

      assert_match(/\Abignum too big to convert/, error.message)
    end
  end

  def test_zeros_keeps_valid_sizes
    assert_zero_matrix(matrix.zeros(2, 3), 2, 3)
    assert_zero_matrix(matrix.zeros(0, 3), 0, 3)
    assert_zero_matrix(matrix.zeros(1, 0), 1, 0)
    assert_zero_matrix(matrix.zeros(2.5, 3), 2, 3)
    assert_zero_matrix(matrix.zeros(-0.5, 3), 0, 3)
  end

  def test_zeros_keeps_type_errors
    error = assert_raises(TypeError) { matrix.zeros('2', 3) }

    assert_equal 'no implicit conversion of String into Integer', error.message

    error = assert_raises(TypeError) { matrix.zeros(nil, 3) }

    assert_equal 'no implicit conversion of nil into Integer', error.message
  end

  def test_vector_alloc_rejects_negative_size
    assert_argument_error(ALLOC_NEGATIVE) { vector.alloc(-1) }
    assert_argument_error(ALLOC_NEGATIVE) { vector.alloc(-(2**64)) }
  end

  def test_vector_alloc_keeps_valid_sizes
    assert_equal [], vector.alloc(0).to_a
    assert_equal [0.0] * 5, vector.alloc(5).to_a
    assert_equal [0.0, 0.0], vector.alloc(2.5).to_a
    assert_equal [1.0, 2.0], vector.alloc([1.0, 2.0]).to_a
  end

  def test_vector_alloc_keeps_errors_for_sizes_that_are_too_large
    error = assert_raises(ArgumentError) { vector.alloc(2**(SIZE_T_BITS - 2)) }

    assert_match(/\Ainteger overflow/, error.message)

    error = assert_raises(RangeError) { vector.alloc(2**SIZE_T_BITS) }

    assert_match(/\Abignum too big to convert/, error.message)
  end

  def test_float_sizes_that_are_out_of_range_keep_range_error
    [-> { vector.alloc(Float::INFINITY) }, -> { matrix.zeros(1e30, 1) }, -> { matrix.zeros(Float::NAN, 1) }].each do |call|
      error = assert_raises(RangeError, &call)

      assert_instance_of RangeError, error
      assert_match(/\Afloat \S+ out of range/, error.message)
    end
  end

  def test_incremental_svd_update_rejects_new_vector_of_wrong_length
    assert_argument_error(/\Anew_vector size \(1\) must equal row count \(4\)\z/) do
      basis.incremental_svd_update(singular_values, vector.alloc([1.0]), 10, 1e-10)
    end
    assert_argument_error(/\Anew_vector size \(6\) must equal row count \(4\)\z/) do
      basis.incremental_svd_update(singular_values, vector.alloc([1.0] * 6), 10, 1e-10)
    end
  end

  def test_incremental_svd_update_rejects_singular_values_of_wrong_length
    assert_argument_error(/\Asingular_values size \(1\) must equal column count \(2\)\z/) do
      basis.incremental_svd_update(vector.alloc([2.0]), new_document, 10, 1e-10)
    end
    assert_argument_error(/\Asingular_values size \(5\) must equal column count \(2\)\z/) do
      basis.incremental_svd_update(vector.alloc([2.0, 1.0, 0.5, 0.25, 0.1]), new_document, 10, 1e-10)
    end
  end

  def test_incremental_svd_update_keeps_result_for_matching_sizes
    new_u, new_singular_values = basis.incremental_svd_update(singular_values, new_document, 10, 1e-10)
    updated = ::Matrix.rows(UPDATED_BASIS)
    expected_values = (updated.transpose * updated).eigen.eigenvalues.map { |value| Math.sqrt(value) }
    u = ::Matrix.rows(new_u.to_a)
    reconstructed = u * ::Matrix.diagonal(*new_singular_values.to_a.map { |value| value**2 }) * u.transpose

    assert_nested_in_delta expected_values.sort.reverse, new_singular_values.to_a.sort.reverse
    assert_nested_in_delta (updated * updated.transpose).to_a, reconstructed.to_a
  end

  def test_incremental_svd_update_keeps_result_for_vector_in_span
    in_span = vector.alloc([1.0, 2.0, 0.0, 0.0])
    new_u, new_singular_values = basis.incremental_svd_update(singular_values, in_span, 10, 1e-10)

    assert_equal basis.to_a, new_u.to_a
    assert_equal singular_values.to_a, new_singular_values.to_a
  end

  private

  def matrix = Classifier::Linalg::Matrix
  def vector = Classifier::Linalg::Vector

  def basis
    matrix.alloc([[1.0, 0.0], [0.0, 1.0], [0.0, 0.0], [0.0, 0.0]])
  end

  def singular_values = vector.alloc([2.0, 1.0])
  def new_document = vector.alloc([1.0, 1.0, 1.0, 1.0])

  def assert_argument_error(pattern, &)
    error = assert_raises(ArgumentError, &)

    assert_match pattern, error.message
  end

  def assert_zero_matrix(result, rows, cols)
    assert_equal [rows, cols], [result.row_size, result.column_size]
    assert_equal Array.new(rows) { [0.0] * cols }, result.to_a
  end

  def assert_nested_in_delta(expected, actual)
    assert_equal expected.flatten.size, actual.flatten.size
    expected.flatten.zip(actual.flatten).each { |want, got| assert_in_delta want, got, 1e-9 }
  end
end
