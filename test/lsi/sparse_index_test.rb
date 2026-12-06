require_relative '../test_helper'

class SparseIndexTest < Minitest::Test
  CORPUS = {
    'a1' => ['zorp blik frub zorp', :alpha], 'a2' => ['zorp frub quom', :alpha],
    'a3' => ['blik zorp tark', :alpha], 'a4' => ['frub blik zorp quom', :alpha],
    'b1' => ['vlim drek plon vlim', :beta], 'b2' => ['drek plon skib', :beta],
    'b3' => ['vlim skib drek tark', :beta], 'b4' => ['plon vlim mork', :beta],
    'g1' => ['gant trup mork gant', :gamma], 'g2' => ['trup gant skib', :gamma],
    'g3' => ['mork trup gant quom', :gamma], 'g4' => ['gant mork trup', :gamma]
  }.freeze

  # Reference values from the pure Ruby backend, whose SVD matches Matrix#eigen.
  SINGULAR_VALUES = [2.1921616653, 2.0461300559, 1.8776528651, 1.1549098182, 0.9702551916,
                     0.7318698973, 0.6174606233, 0.4458907879, 0.3930944465].freeze
  QUERY_SCORES = {
    'a1' => 0.8601000532, 'a2' => 0.316903241, 'a3' => 0.9474470388, 'a4' => 0.5003607984,
    'b1' => 0.0010057743, 'b2' => 0.315484733, 'b3' => 0.4989019035, 'b4' => -0.0009733194,
    'g1' => -0.0041844377, 'g2' => 0.3159911549, 'g3' => -0.0024253158, 'g4' => 0.0072916793
  }.freeze
  ITEM_SCORES = {
    'a1' => -0.0041709607, 'a2' => 0.0138733856, 'a3' => 0.3256134014, 'a4' => -0.0151287063,
    'b1' => 0.8654511855, 'b2' => 0.6316505238, 'b3' => 0.9911480917, 'b4' => 0.3151756165,
    'g1' => 0.0012142064, 'g2' => 0.3197373435, 'g3' => -0.0022226742, 'g4' => -0.0027545898
  }.freeze
  NORM_SCORES = {
    'a1' => -0.0051166548, 'a2' => 0.0284270858, 'a3' => 0.0211111794, 'a4' => -0.0376859697,
    'b1' => 0.2802942663, 'b2' => 0.3345120764, 'b3' => 0.2684810503, 'b4' => 0.3286367499,
    'g1' => 0.692320203, 'g2' => 0.3432650628, 'g3' => 0.5771160484, 'g4' => 0.6890168586
  }.freeze

  def setup
    @lsi = Classifier::LSI.new(auto_rebuild: false)
    CORPUS.each { |key, (text, category)| @lsi.add_item(key, category) { text } }
    @lsi.build_index
  end

  def test_singular_values_match_reference
    assert_scores_close SINGULAR_VALUES, @lsi.singular_values
  end

  def test_unindexed_query_scores_match_reference
    assert_proximity QUERY_SCORES, @lsi.proximity_array_for_content('zorp blik tark skib')
  end

  def test_indexed_item_scores_match_reference
    assert_proximity ITEM_SCORES, @lsi.proximity_array_for_content('b3')
  end

  def test_normalized_query_scores_match_reference
    assert_proximity NORM_SCORES, @lsi.proximity_norms_for_content('drek mork gant')
  end

  def test_classification_matches_reference
    queries = ['zorp blik tark skib', 'drek mork gant', 'gant trup quom']

    assert_equal(%i[alpha gamma gamma], queries.map { |query| @lsi.classify(query) })
  end

  def test_highest_ranked_stems_match_reference
    stems = %w[a1 b3 g3].map { |key| @lsi.highest_ranked_stems(key, 3) }

    assert_equal [%i[zorp frub blik], %i[tark vlim drek], %i[gant quom mork]], stems
  end

  def test_fewer_terms_than_documents_matches_reference
    lsi = Classifier::LSI.new(auto_rebuild: false)
    %w[zorp blik zorp blik zorp blik].each_with_index do |word, index|
      lsi.add_item("s#{index}", index.even? ? :x : :y) { "#{word} #{word} zorp" }
    end
    lsi.build_index

    assert_scores_close [5.65152984, 2.7486083522], lsi.singular_values
    expected = { 's0' => 3.0, 's1' => 2.8149561447, 's2' => 3.0, 's3' => 2.8149561447, 's4' => 3.0, 's5' => 2.8149561447 }

    assert_proximity expected, lsi.proximity_array_for_content('zorp blik')
  end

  def test_marshal_round_trip_keeps_query_scores
    restored = Marshal.load(Marshal.dump(@lsi))

    assert_proximity QUERY_SCORES, restored.proximity_array_for_content('zorp blik tark skib')
  end

  def test_native_item_vectors_use_reduced_dimensions
    skip 'native backend only' unless Classifier::LSI.native_available?

    assert_equal @lsi.singular_values.size, @lsi.send(:node_for_content_unlocked, 'a1').lsi_vector.size
  end

  def test_native_sparse_gram_computes_document_dot_products
    skip 'native backend only' unless Classifier::LSI.native_available?

    gram = Classifier::Linalg::Matrix.sparse_gram([[0, 2], [1, 2], []], [[1.0, 2.0], [3.0, 4.0], []])

    assert_equal [[5.0, 8.0, 0.0], [8.0, 25.0, 0.0], [0.0, 0.0, 0.0]], gram.to_a
  end

  def test_native_sparse_gram_rejects_bad_arguments
    skip 'native backend only' unless Classifier::LSI.native_available?

    gram = Classifier::Linalg::Matrix.method(:sparse_gram)

    assert_raises(ArgumentError) { gram.call([[0]], []) }
    assert_raises(ArgumentError) { gram.call([[0, 1]], [[1.0]]) }
    assert_raises(ArgumentError) { gram.call([[1, -1]], [[1.0, 2.0]]) }
    assert_raises(TypeError) { gram.call([[0], 'x'], [[1.0], [1.0]]) }
    assert_raises(TypeError) { gram.call([[0, 'a']], [[1.0, 2.0]]) }
    assert_raises(TypeError) { gram.call([[0]], [['heavy']]) }
    assert_equal [[9.0]], gram.call([[0]], [[3]]).to_a
  end

  def test_native_symmetric_eigen_reconstructs_matrix
    skip 'native backend only' unless Classifier::LSI.native_available?

    rows = [[4.0, 1.0, 2.0, 0.5], [1.0, 3.0, 0.0, 1.0], [2.0, 0.0, 5.0, 1.5], [0.5, 1.0, 1.5, 2.0]]
    values, vectors = Classifier::Linalg::Matrix.alloc(*rows).symmetric_eigen
    basis = vectors.to_a

    assert_equal values.sort.reverse, values
    4.times do |i|
      4.times do |j|
        rebuilt = 4.times.sum { |k| values[k] * basis[k][i] * basis[k][j] }

        assert_in_delta rows[i][j], rebuilt, 1e-9
        assert_in_delta(i == j ? 1.0 : 0.0, 4.times.sum { |k| basis[i][k] * basis[j][k] }, 1e-9)
      end
    end
  end

  def test_native_scaled_rows_selects_and_scales_rows
    skip 'native backend only' unless Classifier::LSI.native_available?

    matrix = Classifier::Linalg::Matrix.alloc([1.0, 2.0], [3.0, 4.0], [5.0, 6.0])

    assert_equal [[10.0, 12.0], [0.5, 1.0]], matrix.scaled_rows([2, 0], [2.0, 0.5]).to_a
  end

  private

  def assert_scores_close(expected, actual)
    assert_equal expected.size, actual.size
    expected.zip(actual).each { |want, got| assert_in_delta want, got, 1e-8 }
  end

  def assert_proximity(expected, pairs)
    actual = pairs.to_h

    assert_equal expected.keys.sort, actual.keys.sort
    expected.each { |key, score| assert_in_delta score, actual[key], 1e-8, "score for #{key}" }
  end
end
