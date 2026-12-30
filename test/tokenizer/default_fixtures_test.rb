require_relative '../test_helper'
require_relative '../fixtures/default_tokenizer/generate'

# Proves the default tokenization path is unchanged. The fixtures were made
# from master cf422d7 (before Classifier::Tokenizer) and the published 2.7.2
# gem; see test/fixtures/default_tokenizer/generate.rb. On x86-64 Linux, where
# the fixtures were made, pure Ruby scores are compared with assert_equal. Math
# libraries and compilers round the last digits differently, so on other
# platforms and with the C extension the scores must agree to 12 decimal places. That noise also picks the order of
# LSI results with equal scores, so an item may be replaced by one with the same score.
# Votes and neighbors below that limit are ignored, and so are the LSI and KNN
# results that only they decide.
class DefaultFixturesTest < Minitest::Test
  F = DefaultTokenizerFixtures
  REFERENCE_PLATFORM = RUBY_PLATFORM.match?(/\Ax86_64-linux(-gnu)?\z/)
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
    expected = without_noise_votes(expected)
    actual = without_noise_votes(actual)
    return assert_equal(expected, actual) if REFERENCE_PLATFORM && F.backend == 'ruby'

    lsi = F.lsi
    ties = F::QUERIES.map do |query|
      { array: tied_items(lsi.proximity_array_for_content(query)), norms: tied_items(lsi.proximity_norms_for_content(query)) }
    end

    assert_close without_noise(expected, ties), without_noise(actual, ties)
  end

  # In cf422d7, KNN neighbors without a real similarity also voted. Where they
  # voted next to a similar neighbor, only the neighbors are compared.
  def without_noise_votes(scores)
    knn = scores['knn'].map do |result|
      similar, noise = result['neighbors'].partition { |_, _, score| score > Classifier::KNN::NOISE_SIMILARITY }
      similar.any? && noise.any? ? result.slice('neighbors') : result
    end
    scores.merge('knn' => knn)
  end

  def tied_items(scores)
    scores.to_h do |item, score|
      [item, scores.select { |_, other| (other - score).abs <= TOLERANCE }.map(&:first).sort]
    end
  end

  def without_noise(scores, ties)
    lsi = scores['lsi'].zip(ties).map do |result, tied|
      votes = result['vote'].select { |_, weight| weight.abs > TOLERANCE }
      decided = votes.empty? ? result.except('classify', 'confidence') : result
      decided.merge('vote' => votes,
                    'search' => result['search'].map { |item| tied[:norms].fetch(item) },
                    'find_related' => result['find_related'].map { |item| tied[:array].fetch(item) })
    end
    knn = scores['knn'].zip(ties).map do |result, tied|
      similar, noise = result['neighbors'].partition { |_, _, score| score.abs > TOLERANCE }
      neighbors = similar.map { |item, category, score| [tied[:array].fetch(item), category, score] }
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
      assert_equal expected.keys.sort, actual.keys.sort, path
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

    assert_equal normalize(F.scores(default_models)), normalize(F.scores(default_models(**tokenizers)))
  end

  def test_packed_arena_is_not_a_runtime_dependency
    spec = Gem::Specification.load(File.expand_path('../../classifier.gemspec', __dir__))

    assert_equal %w[matrix mutex_m rake], spec.runtime_dependencies.map(&:name).sort
  end
end
