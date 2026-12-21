require_relative '../test_helper'

class ContentNodeTest < Minitest::Test
  def setup
    @word_list = Classifier::WordList.new
    @word_list.add_word(:alpha)
    @word_list.add_word(:beta)
    @word_list.add_word(:gamma)
  end

  def test_raw_vector_with_scales_multi_term_documents
    # Asymmetric counts: the total is 4, the association total is
    # (1/4)ln(1/4) + (3/4)ln(3/4), and each counted term scales to
    # log(count + 1) over the magnitude of that association total.
    node = Classifier::ContentNode.new({ alpha: 1, beta: 3 })
    vector = node.raw_vector_with(@word_list)

    total = 4.0
    first_share = 1.0 / total
    second_share = 3.0 / total
    weighted_total = (first_share * Math.log(first_share)) + (second_share * Math.log(second_share))
    divisor = weighted_total.abs

    assert_in_delta Math.log(2.0) / divisor, vector.to_a[0], 1e-12
    assert_in_delta Math.log(4.0) / divisor, vector.to_a[1], 1e-12
    assert_in_delta 0.0, vector.to_a[2], 1e-12
    assert_equal 3, vector.size
  end

  def test_raw_vector_with_normalizes_the_stored_vector
    node = Classifier::ContentNode.new({ alpha: 1, beta: 3 })
    node.raw_vector_with(@word_list)

    total = 4.0
    first_share = 1.0 / total
    second_share = 3.0 / total
    weighted_total = (first_share * Math.log(first_share)) + (second_share * Math.log(second_share))
    divisor = weighted_total.abs
    first = Math.log(2.0) / divisor
    second = Math.log(4.0) / divisor
    magnitude = Math.sqrt((first * first) + (second * second))

    norm = node.raw_norm.to_a

    assert_in_delta 1.0, norm.sum { |value| value * value }, 1e-12
    assert_in_delta first / magnitude, norm[0], 1e-12
    assert_in_delta second / magnitude, norm[1], 1e-12
    assert_in_delta 0.0, norm[2], 1e-12
  end

  def test_raw_vector_with_raises_domain_error_for_negative_counts
    # Scaling applies because the document has more than one term and
    # its total exceeds one word. A term below -1 puts log(count + 1)
    # outside the log domain, so the call raises Math::DomainError.
    node = Classifier::ContentNode.new({ alpha: -2, beta: 4 })

    assert_raises(Math::DomainError) { node.raw_vector_with(@word_list) }
  end

  def test_raw_vector_with_leaves_single_unique_term_unscaled
    node = Classifier::ContentNode.new({ alpha: 7 })
    vector = node.raw_vector_with(@word_list)

    assert_equal [7, 0, 0], vector.to_a
  end

  def test_raw_vector_with_ignores_words_outside_the_word_list
    node = Classifier::ContentNode.new({ alpha: 1, zebra: 9 })
    vector = node.raw_vector_with(@word_list)

    assert_equal [1, 0, 0], vector.to_a
  end

  def test_raw_vector_with_empty_word_hash_is_all_zeros
    node = Classifier::ContentNode.new({})
    vector = node.raw_vector_with(@word_list)

    assert_equal [0, 0, 0], vector.to_a
    assert_equal [0.0, 0.0, 0.0], node.raw_norm.to_a
  end

  def test_raw_vector_with_empty_word_list_is_empty
    node = Classifier::ContentNode.new({ alpha: 1 })
    vector = node.raw_vector_with(Classifier::WordList.new)

    assert_equal [], vector.to_a
  end

  def test_search_vectors_fall_back_to_the_raw_pair
    node = Classifier::ContentNode.new({ alpha: 1 })

    assert_nil node.search_vector
    assert_nil node.search_norm

    node.raw_vector_with(@word_list)

    assert_equal node.raw_vector.to_a, node.search_vector.to_a
    assert_equal node.raw_norm.to_a, node.search_norm.to_a
  end

  def test_sparse_raw_vector_with_empty_word_hash
    node = Classifier::ContentNode.new({})
    indices, values = node.sparse_raw_vector_with(@word_list)

    assert_empty indices
    assert_empty values
  end

  def test_sparse_raw_vector_with_single_term_is_unweighted
    node = Classifier::ContentNode.new({ alpha: 2 })
    indices, values = node.sparse_raw_vector_with(@word_list)

    assert_equal [0], indices
    assert_equal [2.0], values
  end

  def test_sparse_raw_vector_with_filters_and_sorts_by_index
    # zebra is outside the word list and beta has a zero count; the rest
    # are weighted by their share of the remaining total, sorted by index.
    node = Classifier::ContentNode.new({ gamma: 2, alpha: 1, zebra: 5, beta: 0 })
    indices, values = node.sparse_raw_vector_with(@word_list)

    assert_equal [0, 2], indices

    total = 3.0
    first_share = 1.0 / total
    second_share = 2.0 / total
    weighted_total = (first_share * Math.log(first_share)) + (second_share * Math.log(second_share))
    divisor = weighted_total.abs

    assert_in_delta Math.log(2.0) / divisor, values[0], 1e-12
    assert_in_delta Math.log(3.0) / divisor, values[1], 1e-12
  end
end
