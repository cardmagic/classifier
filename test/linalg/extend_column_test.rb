require_relative '../test_helper'

# Direct coverage for the Matrix.extend_column singleton wrapper registered in
# ext/classifier/incremental_svd.c. The C helper behind it runs through the
# incremental SVD update path, but the Ruby wrapper's own argument checks and
# result wrapping had no dedicated test.
return unless Classifier::LSI.backend == :native

class LinalgExtendColumnTest < Minitest::Test
  NativeMatrix = Classifier::Linalg::Matrix
  NativeVector = Classifier::Linalg::Vector

  MATRIX_TYPE_MESSAGE = 'wrong argument type Array (expected Classifier::Linalg::Matrix)'.freeze
  VECTOR_TYPE_MESSAGE = 'wrong argument type Array (expected Classifier::Linalg::Vector)'.freeze
  SIZE_MISMATCH_MESSAGE = 'Matrix rows (1) must match vector size (3)'.freeze

  def test_extend_column_appends_the_vector_as_a_new_last_column
    matrix = NativeMatrix.alloc([[1.0, 2.0], [3.0, 4.0], [5.0, 6.0]])
    vector = NativeVector.alloc([7.0, 8.0, 9.0])

    extended = NativeMatrix.extend_column(matrix, vector)

    assert_equal 3, extended.row_size
    assert_equal 3, extended.column_size
    assert_equal [[1.0, 2.0, 7.0], [3.0, 4.0, 8.0], [5.0, 6.0, 9.0]], extended.to_a
    assert_equal [7.0, 8.0, 9.0], extended.column(2).to_a
    assert_in_delta 7.0, extended[0, 2], 1e-12
    assert_in_delta 9.0, extended[2, 2], 1e-12
  end

  def test_extend_column_returns_a_new_matrix_and_leaves_its_inputs_unchanged
    matrix = NativeMatrix.alloc([[1.0, 2.0], [3.0, 4.0]])
    vector = NativeVector.alloc([5.0, 6.0])

    extended = NativeMatrix.extend_column(matrix, vector)

    assert_instance_of NativeMatrix, extended
    refute_same matrix, extended
    assert_equal [[1.0, 2.0], [3.0, 4.0]], matrix.to_a
    assert_equal [5.0, 6.0], vector.to_a
  end

  def test_extend_column_rejects_a_first_argument_that_is_not_a_matrix
    error = assert_raises(TypeError) do
      NativeMatrix.extend_column([[1.0, 2.0]], NativeVector.alloc([1.0]))
    end

    assert_equal MATRIX_TYPE_MESSAGE, error.message
  end

  def test_extend_column_rejects_a_second_argument_that_is_not_a_vector
    error = assert_raises(TypeError) do
      NativeMatrix.extend_column(NativeMatrix.alloc([[1.0]]), [1.0])
    end

    assert_equal VECTOR_TYPE_MESSAGE, error.message
  end

  def test_extend_column_rejects_a_vector_whose_size_does_not_match_the_row_count
    matrix = NativeMatrix.alloc([[1.0, 2.0]])

    error = assert_raises(ArgumentError) do
      NativeMatrix.extend_column(matrix, NativeVector.alloc([1.0, 2.0, 3.0]))
    end

    assert_equal SIZE_MISMATCH_MESSAGE, error.message
  end

  def test_extend_column_of_a_matrix_with_no_columns_returns_only_the_vector
    matrix = NativeMatrix.zeros(2, 0)

    extended = NativeMatrix.extend_column(matrix, NativeVector.alloc([1.0, 2.0]))

    assert_equal [[1.0], [2.0]], extended.to_a
    assert_equal [2, 1], extended.size
  end
end
