require_relative '../test_helper'
require_relative '../fixtures/default_tokenizer/generate'

# Proves the default tokenization path is unchanged. The fixtures were made
# from master cf422d7 (before Classifier::Tokenizer) and the published 2.7.2
# gem; see test/fixtures/default_tokenizer/generate.rb. On x86-64 Linux, where
# the fixtures were made, scores are compared with assert_equal. Math libraries
# and compilers of other platforms round the last digits differently, so there
# the scores must agree to 12 decimal places. That noise also picks the order of
# LSI results with equal scores, so ranked items are compared by their score.
# Votes and neighbors below that limit are ignored, and so are the KNN results
# that such neighbors decide.
class DefaultFixturesTest < Minitest::Test
  F = DefaultTokenizerFixtures
  REFERENCE_PLATFORM = RUBY_PLATFORM.match?(/x86_64-linux/)
  TOLERANCE = 1e-12

  def fixture(name)
    JSON.parse(File.read(File.join(F::DIR, name)))
  end

  def backend_fixture(name)
    fixture("#{name}-#{F.backend}.json")
  end

  # Round-trips through JSON so floats compare exactly with the stored values.
  def normalize(value)
    JSON.parse(JSON.generate(value))
  end

  def default_models(**tokenizers)
    {
      bayes: F.bayes(**tokenizers.fetch(:bayes, {})),
      logistic_regression: F.logistic_regression(**tokenizers.fetch(:logistic_regression, {})),
      lsi: F.lsi(**tokenizers.fetch(:lsi, {})),
      knn: F.knn(**tokenizers.fetch(:knn, {})),
      tfidf: F.tfidf(**tokenizers.fetch(:tfidf, {}))
    }
  end

  def assert_same_scores(expected, actual)
    return assert_equal(expected, actual) if REFERENCE_PLATFORM

    lsi = F.lsi
    similarities = F::QUERIES.map { |query| lsi.proximity_array_for_content(query).to_h }

    assert_close without_noise(expected, similarities), without_noise(actual, similarities)
  end

  def without_noise(scores, similarities)
    lsi = scores['lsi'].zip(similarities).map do |result, similarity|
      result.merge('vote' => result['vote'].select { |_, weight| weight > TOLERANCE },
                   'search' => result['search'].map { |item| similarity.fetch(item) },
                   'find_related' => result['find_related'].map { |item| similarity.fetch(item) })
    end
    knn = scores['knn'].zip(similarities).map do |result, similarity|
      related, noise = result['neighbors'].partition { |_, _, score| score > TOLERANCE }
      neighbors = related.map { |item, category, score| [similarity.fetch(item), category, score] }
      noise.empty? ? result.merge('neighbors' => neighbors) : { 'neighbors' => neighbors }
    end
    scores.merge('lsi' => lsi, 'knn' => knn)
  end

  def assert_close(expected, actual, path = 'fixture')
    case expected
    when nil

      assert_nil actual, path
    when Float

      assert_in_delta expected, actual, TOLERANCE, path
    when Hash
      assert_equal expected.keys, actual.keys, path
      expected.each { |key, value| assert_close(value, actual[key], "#{path}.#{key}") }
    when Array
      assert_equal expected.size, actual.size, path
      expected.each_with_index { |value, index| assert_close(value, actual[index], "#{path}[#{index}]") }
    else
      assert_equal expected, actual, path
    end
  end

  def test_string_tokenizers_match_cf422d7
    assert_equal fixture('tokens.json'), normalize(F.tokens)
  end

  def test_default_tokenizer_matches_string_methods
    fixture('tokens.json').each do |entry|
      min = entry['min_word_length']
      with_symbols = Classifier::Tokenizer::Default.new(min_word_length: min, symbols: true)
      without_symbols = Classifier::Tokenizer::Default.new(min_word_length: min, symbols: false)

      assert_equal entry['word_hash'], F.pairs(Classifier::Tokenizer.term_counts(with_symbols, entry['text']))
      assert_equal entry['clean_word_hash'], F.pairs(Classifier::Tokenizer.term_counts(without_symbols, entry['text']))
    end
  end

  def test_scores_match_cf422d7
    assert_same_scores backend_fixture('scores'), normalize(F.scores(default_models))
  end

  def test_models_saved_by_2_7_2_score_as_cf422d7
    expected = backend_fixture('legacy-scores')
    actual = normalize(F.legacy_scores)

    assert_equal expected.keys, actual.keys
    expected.each { |format, scores| assert_same_scores scores, actual[format] }
  end

  def test_to_json_without_tokenizer_matches_cf422d7
    default_models.each do |name, model|
      expected = File.read(File.join(F::DIR, "to_json-#{name}-#{F.backend}.json"))
      next assert_equal(expected, model.to_json, name) if REFERENCE_PLATFORM

      assert_close JSON.parse(expected), JSON.parse(model.to_json), name.to_s
    end
  end

  def test_default_tokenizer_object_scores_like_no_tokenizer
    legacy_symbols = { bayes: true, logistic_regression: true, lsi: false, knn: false, tfidf: false }
    tokenizers = legacy_symbols.transform_values do |symbols|
      { tokenizer: Classifier::Tokenizer::Default.new(symbols: symbols) }
    end

    assert_same_scores backend_fixture('scores'), normalize(F.scores(default_models(**tokenizers)))
  end

  def test_packed_arena_is_not_a_runtime_dependency
    spec = Gem::Specification.load(File.expand_path('../../classifier.gemspec', __dir__))

    assert_equal %w[matrix mutex_m rake], spec.runtime_dependencies.map(&:name).sort
  end
end
