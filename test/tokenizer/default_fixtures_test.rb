require_relative '../test_helper'
require_relative '../fixtures/default_tokenizer/generate'

# Proves the default tokenization path is unchanged. The fixtures were made
# from master cf422d7 (before Classifier::Tokenizer) and the published 2.7.2
# gem; see test/fixtures/default_tokenizer/generate.rb. Scores are compared
# with assert_equal, never a delta.
class DefaultFixturesTest < Minitest::Test
  F = DefaultTokenizerFixtures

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
    assert_equal backend_fixture('scores'), normalize(F.scores(default_models))
  end

  def test_models_saved_by_2_7_2_score_as_cf422d7
    assert_equal backend_fixture('legacy-scores'), normalize(F.legacy_scores)
  end

  def test_to_json_without_tokenizer_matches_cf422d7
    default_models.each do |name, model|
      assert_equal File.read(File.join(F::DIR, "to_json-#{name}-#{F.backend}.json")), model.to_json, name
    end
  end

  def test_default_tokenizer_object_scores_like_no_tokenizer
    legacy_symbols = { bayes: true, logistic_regression: true, lsi: false, knn: false, tfidf: false }
    tokenizers = legacy_symbols.transform_values do |symbols|
      { tokenizer: Classifier::Tokenizer::Default.new(symbols: symbols) }
    end

    assert_equal backend_fixture('scores'), normalize(F.scores(default_models(**tokenizers)))
  end

  def test_runtime_dependencies_include_packed_arena
    spec = Gem::Specification.load(File.expand_path('../../classifier.gemspec', __dir__))

    assert_equal %w[mutex_m rake matrix packed_arena].sort, spec.runtime_dependencies.map(&:name).sort
    dependency = spec.runtime_dependencies.find { |entry| entry.name == 'packed_arena' }

    assert dependency.requirement.satisfied_by?(Gem::Version.new('0.3.0'))
    refute dependency.requirement.satisfied_by?(Gem::Version.new('0.2.0'))
    refute dependency.requirement.satisfied_by?(Gem::Version.new('0.4.0'))
  end
end
