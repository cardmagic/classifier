require_relative '../test_helper'

return unless Classifier::LSI.backend == :native

class LinalgArgumentTypesTest < Minitest::Test
  NativeMatrix = Classifier::Linalg::Matrix
  NativeVector = Classifier::Linalg::Vector

  ALLOC_MESSAGE = 'Matrix.alloc expects an Array of rows'.freeze
  MATRIX_LOAD_MESSAGE = 'Matrix._load expects an Array of rows'.freeze
  VECTOR_LOAD_MESSAGE = 'Vector._load expects an Array'.freeze
  EXPECTED_ARRAY_MESSAGE = 'expected Array'.freeze

  def test_matrix_alloc_rejects_integer_arguments
    assert_type_error(ALLOC_MESSAGE) { NativeMatrix.alloc(1, 2, 3) }
  end

  def test_matrix_alloc_rejects_integer_row
    assert_type_error(ALLOC_MESSAGE) { NativeMatrix.alloc([[1, 2], 3]) }
  end

  def test_matrix_alloc_rejects_string_row
    assert_type_error(ALLOC_MESSAGE) { NativeMatrix.alloc([[1, 2], 'ab']) }
  end

  def test_matrix_alloc_rejects_nil_row
    assert_type_error(ALLOC_MESSAGE) { NativeMatrix.alloc([[1, 2], nil]) }
  end

  def test_matrix_alloc_rejects_nil_argument
    assert_type_error(ALLOC_MESSAGE) { NativeMatrix.alloc(nil) }
  end

  def test_matrix_alloc_rejects_string_argument
    assert_type_error(ALLOC_MESSAGE) { NativeMatrix.alloc('ab') }
  end

  def test_matrix_alloc_rejects_vector_argument
    assert_type_error(ALLOC_MESSAGE) { NativeMatrix.alloc(NativeVector.alloc([1.0, 2.0])) }
  end

  def test_matrix_alloc_message_names_the_row_and_its_class
    error = assert_raises(TypeError) { NativeMatrix.alloc([[1, 2], 3]) }

    assert_equal "#{ALLOC_MESSAGE} (got Integer for row 1)", error.message
  end

  def test_matrix_load_rejects_integer
    assert_type_error(MATRIX_LOAD_MESSAGE) { NativeMatrix._load(serialized(5)) }
  end

  def test_matrix_load_rejects_nil
    assert_type_error(MATRIX_LOAD_MESSAGE) { NativeMatrix._load(serialized(nil)) }
  end

  def test_matrix_load_rejects_hash
    assert_type_error(MATRIX_LOAD_MESSAGE) { NativeMatrix._load(serialized({})) }
  end

  def test_matrix_load_rejects_string
    assert_type_error(MATRIX_LOAD_MESSAGE) { NativeMatrix._load(serialized('abc')) }
  end

  def test_matrix_load_rejects_flat_array
    assert_type_error(MATRIX_LOAD_MESSAGE) { NativeMatrix._load(serialized([1.0, 2.0])) }
  end

  def test_matrix_load_rejects_integer_row
    assert_type_error(MATRIX_LOAD_MESSAGE) { NativeMatrix._load(serialized([[1, 2], 3])) }
  end

  def test_matrix_load_rejects_string_row
    assert_type_error(MATRIX_LOAD_MESSAGE) { NativeMatrix._load(serialized([[1, 2], 'ab'])) }
  end

  def test_matrix_load_message_names_the_decoded_class
    error = assert_raises(TypeError) { NativeMatrix._load(serialized({})) }

    assert_equal "#{MATRIX_LOAD_MESSAGE} (got Hash)", error.message
  end

  def test_matrix_load_message_names_the_row_and_its_class
    error = assert_raises(TypeError) { NativeMatrix._load(serialized([1.0, 2.0])) }

    assert_equal "#{MATRIX_LOAD_MESSAGE} (got Float for row 0)", error.message
  end

  def test_vector_load_rejects_integer
    assert_type_error(VECTOR_LOAD_MESSAGE) { NativeVector._load(serialized(5)) }
  end

  def test_vector_load_rejects_nil
    assert_type_error(VECTOR_LOAD_MESSAGE) { NativeVector._load(serialized(nil)) }
  end

  def test_vector_load_rejects_string
    assert_type_error(VECTOR_LOAD_MESSAGE) { NativeVector._load(serialized('aaaa')) }
  end

  def test_vector_load_rejects_hash
    assert_type_error(VECTOR_LOAD_MESSAGE) { NativeVector._load(serialized({})) }
  end

  def test_vector_load_message_names_the_decoded_class
    error = assert_raises(TypeError) { NativeVector._load(serialized(5)) }

    assert_equal "#{VECTOR_LOAD_MESSAGE} (got Integer)", error.message
  end

  def test_matrix_alloc_still_rejects_ragged_rows
    error = assert_raises(ArgumentError) { NativeMatrix.alloc([1, 2], [3]) }

    assert_equal 'All rows must have the same length', error.message
  end

  def test_matrix_load_still_rejects_ragged_rows
    error = assert_raises(ArgumentError) { NativeMatrix._load(serialized([[1, 2], [3]])) }

    assert_equal 'All rows must have the same length', error.message
  end

  def test_matrix_alloc_accepts_an_array_of_rows_and_separate_rows
    assert_equal [[1.0, 2.0], [3.0, 4.0]], NativeMatrix.alloc([[1, 2], [3, 4]]).to_a
    assert_equal [[1.0, 2.0], [3.0, 4.0]], NativeMatrix.alloc([1, 2], [3, 4]).to_a
  end

  def test_matrix_alloc_accepts_a_single_row
    matrix = NativeMatrix.alloc([1, 2])

    assert_equal [1, 2], matrix.size
    assert_equal [[1.0, 2.0]], matrix.to_a
  end

  def test_matrix_alloc_with_an_empty_row_gives_one_by_zero
    assert_equal [1, 0], NativeMatrix.alloc([]).size
    assert_equal [1, 0], NativeMatrix.alloc([[]]).size
  end

  def test_matrix_alloc_without_arguments_still_raises_argument_error
    error = assert_raises(ArgumentError) { NativeMatrix.alloc }

    assert_equal 'Matrix.alloc requires at least one row', error.message
  end

  def test_matrix_alloc_still_rejects_non_numeric_elements
    single_row_error = assert_raises(TypeError) { NativeMatrix.alloc(['a']) }
    nested_row_error = assert_raises(TypeError) { NativeMatrix.alloc([[1, 'a']]) }

    assert_match(/\Ano implicit conversion (to float from string|of String into Float)\z/, single_row_error.message)
    assert_match(/\Ano implicit conversion (to float from string|of String into Float)\z/, nested_row_error.message)
  end

  def test_matrix_load_builds_the_same_matrices_as_alloc
    assert_equal [[1.0, 2.0], [3.0, 4.0]], NativeMatrix._load(serialized([[1.0, 2.0], [3.0, 4.0]])).to_a
    assert_equal [[1.0, 2.0]], NativeMatrix._load(serialized([[1.0, 2.0]])).to_a
    assert_equal [1, 0], NativeMatrix._load(serialized([[]])).size
  end

  def test_matrix_load_of_an_empty_array_still_raises_argument_error
    error = assert_raises(ArgumentError) { NativeMatrix._load(serialized([])) }

    assert_equal 'Matrix.alloc requires at least one row', error.message
  end

  def test_matrix_round_trip_keeps_one_row_and_empty_matrices
    one_row = NativeMatrix.alloc([[1.0, 2.0]])
    empty = NativeMatrix.alloc([[]])

    assert_equal [[1.0, 2.0]], round_trip(one_row).to_a
    assert_equal [1, 0], round_trip(empty).size
  end

  def test_vector_load_accepts_values_with_an_orientation_flag
    vector = NativeVector._load(serialized([1.0, 2.0, false]))

    assert_equal [1.0, 2.0], vector.to_a
    refute orientation_flag(vector)
  end

  def test_vector_round_trip_keeps_row_and_column_orientation
    vector = NativeVector.alloc([1.0, 2.0])

    refute orientation_flag(round_trip(vector.row))
    assert orientation_flag(round_trip(vector.col))
    assert_equal [1.0, 2.0], round_trip(vector.col).to_a
  end

  def test_sparse_gram_rejects_non_array_indices
    assert_type_error(EXPECTED_ARRAY_MESSAGE) { NativeMatrix.sparse_gram('x', []) }
    assert_type_error(EXPECTED_ARRAY_MESSAGE) { NativeMatrix.sparse_gram(nil, []) }
  end

  def test_sparse_gram_rejects_non_array_values
    assert_type_error(EXPECTED_ARRAY_MESSAGE) { NativeMatrix.sparse_gram([[0]], nil) }
    assert_type_error(EXPECTED_ARRAY_MESSAGE) { NativeMatrix.sparse_gram([[0]], 'x') }
  end

  def test_scaled_rows_rejects_non_array_indices
    matrix = NativeMatrix.alloc([[1.0, 2.0], [3.0, 4.0]])

    assert_type_error(EXPECTED_ARRAY_MESSAGE) { matrix.scaled_rows('x', [1.0]) }
    assert_type_error(EXPECTED_ARRAY_MESSAGE) { matrix.scaled_rows(nil, [1.0]) }
  end

  def test_scaled_rows_rejects_non_array_scales
    matrix = NativeMatrix.alloc([[1.0, 2.0], [3.0, 4.0]])

    assert_type_error(EXPECTED_ARRAY_MESSAGE) { matrix.scaled_rows([0], 'x') }
    assert_type_error(EXPECTED_ARRAY_MESSAGE) { matrix.scaled_rows([0], nil) }
  end

  private

  def assert_type_error(expected_message, &)
    error = assert_raises(TypeError, &)

    assert_includes error.message, expected_message
  end

  def serialized(value)
    Marshal.dump(value)
  end

  def round_trip(object)
    Marshal.load(Marshal.dump(object))
  end

  def orientation_flag(vector)
    Marshal.load(vector._dump(-1)).last
  end
end
