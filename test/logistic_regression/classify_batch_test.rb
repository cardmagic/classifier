require_relative '../classify_batch_helper'

class LogisticRegressionClassifyBatchTest < Minitest::Test
  include ClassifyBatchHelper

  def model(tokenizer: nil, feature_scaling: :log_normalized)
    classifier = Classifier::LogisticRegression.new(:sports, :tech, :food, tokenizer: tokenizer,
                                                                           feature_scaling: feature_scaling)
    classifier.train(**training)
    classifier.fit
  end

  # Twin categories with equal weights and bias: every text they win is a
  # tie, broken toward the first category.
  def tied_model(tokenizer: nil)
    json = {
      version: 1, type: 'logistic_regression', categories: %w[twin_a twin_b other],
      weights: { twin_a: { goal: 1.5, team: 0.5 }, twin_b: { goal: 1.5, team: 0.5 }, other: { code: 2.0 } },
      bias: { twin_a: 0.0, twin_b: 0.0, other: 0.0 }, vocabulary: %w[goal team code], fitted: true,
      feature_scaling: 'log_normalized'
    }
    json[:tokenizer] = Classifier::Tokenizer.dump(tokenizer) if tokenizer
    Classifier::LogisticRegression.from_json(JSON.generate(json))
  end

  def test_batch_includes_ties
    classifier = tied_model(tokenizer: SHAREABLE)
    tied = batch.count do |text|
      probabilities = classifier.probabilities(text).values
      probabilities.count(probabilities.max) > 1
    end

    assert_operator tied, :>, 0
  end

  def test_default_is_serial_and_creates_no_ractor
    classifier = model
    texts = batch
    before = Ractor.count

    assert_equal texts.map { |t| classifier.classify(t) }, classifier.classify_batch(texts)
    assert_equal :serial, Classifier::ParallelBatch.last_mode
    assert_equal before, Ractor.count
  end

  def test_full_parallel_matches_serial
    assert_batch_matches(model(tokenizer: SHAREABLE), batch, :full)
    assert_batch_matches(model(tokenizer: SHAREABLE, feature_scaling: :counts), batch, :full)
    assert_batch_matches(tied_model(tokenizer: SHAREABLE), batch, :full)
  end

  def test_full_parallel_with_regexp_tokenizer_on_ruby4
    skip 'full parallel runs tokenizers in workers on Ruby 4.0 and newer only' unless Classifier::ParallelBatch.full_parallel_supported?

    assert_batch_matches(model(tokenizer: REGEXP_SHAREABLE), batch, :full)
  end

  def test_shareable_tokenizer_runs_hybrid_below_ruby4
    skip 'Ruby 4.0 and newer run it in workers' if Classifier::ParallelBatch.full_parallel_supported?
    skip 'needs Ruby 3.3 or newer' unless Classifier::ParallelBatch.available?

    assert_hybrid_without_worker_tokenizer(model(tokenizer: REGEXP_SHAREABLE), batch)
  end

  def test_shareable_tokenizer_runs_hybrid_when_the_gate_says_below_ruby4
    skip 'needs Ruby 3.3 or newer' unless Classifier::ParallelBatch.available?

    with_seam(:ruby_version, '3.4.9') do
      assert_hybrid_without_worker_tokenizer(model(tokenizer: REGEXP_SHAREABLE), batch)
      assert_hybrid_without_worker_tokenizer(model(tokenizer: SHAREABLE), batch)
    end
  end

  def test_hybrid_matches_serial_with_builtin_pipeline
    assert_batch_matches(model, batch, :hybrid)
    assert_batch_matches(model(feature_scaling: :counts), batch, :hybrid)
    assert_batch_matches(tied_model, batch, :hybrid)
  end

  def test_hybrid_matches_serial_with_non_shareable_tokenizer
    assert_batch_matches(model(tokenizer: MutableTokenizer.new), batch, :hybrid)
  end

  def test_hybrid_matches_serial_with_shareable_tokenizer_that_fails_the_probe
    assert_batch_matches(model(tokenizer: Classifier::Tokenizer::Default.new), batch, :hybrid)
    assert_batch_matches(model(tokenizer: Classifier::Tokenizer::NGram.new(range: [1, 2])), batch, :hybrid)
  end

  def test_native_and_pure_ruby_trained_models_match_serial
    backends = Classifier::LSI.native_available? ? %i[native ruby] : %i[ruby]
    original = Classifier::LSI.backend
    backends.each do |backend|
      Classifier::LSI.backend = backend
      trained = model
      Classifier::LSI.backend = original

      assert_batch_matches(trained, batch, :hybrid)
      json = trained.as_json.merge(tokenizer: Classifier::Tokenizer.dump(SHAREABLE))

      assert_batch_matches(Classifier::LogisticRegression.from_json(JSON.generate(json)), batch, :full)
    end
  ensure
    Classifier::LSI.backend = original
  end

  def test_no_ractor_left_running
    before = Ractor.count
    model(tokenizer: SHAREABLE).classify_batch(batch, parallel: true, workers: 4)
    model.classify_batch(batch, parallel: true, workers: 4)

    assert_ractor_count(before)
  end

  def test_serial_without_usable_ractor
    with_seam(:ractor_api, nil) { assert_serial_batch(model(tokenizer: SHAREABLE), batch) }
  end

  def test_serial_below_supported_ruby
    with_seam(:ruby_version, '3.2.9') { assert_serial_batch(model, batch) }
  end

  def test_serial_when_tokenizer_holds_linalg
    skip 'native extension not loaded' unless linalg?

    assert_serial_batch(model(tokenizer: LinalgTokenizer.new), batch)
  end

  def test_serial_when_snapshot_holds_linalg
    skip 'native extension not loaded' unless linalg?

    classifier = Class.new(Classifier::LogisticRegression) do
      def batch_snapshot = super&.merge(native: Classifier::Linalg::Vector.alloc(2))
    end.new(:sports, :tech)
    classifier.train(sports: training[:sports], tech: training[:tech])
    classifier.fit

    assert_serial_batch(classifier, batch)
  end

  def test_serial_when_subclass_overrides_a_scoring_helper
    classifier = Class.new(Classifier::LogisticRegression) do
      private

      def softmax(scores) = super.transform_values { |p| 1.0 - p }
    end.new(:sports, :tech, :food)
    classifier.train(**training)
    classifier.fit

    assert_serial_batch(classifier, batch)
  end

  def test_tokenizer_that_modifies_its_argument
    assert_mutating_tokenizer_matches(model(tokenizer: MUTATING))
  end

  def test_empty_batch
    assert_empty model.classify_batch([], parallel: true)
    assert_empty Classifier::LogisticRegression.new(:a, :b).classify_batch([], parallel: true)
  end

  def test_not_fitted_raises_before_any_ractor
    classifier = Classifier::LogisticRegression.new(:sports, :tech)
    classifier.train(sports: 'goal team', tech: 'code server')
    serial = assert_raises(Classifier::NotFittedError) { classifier.classify('goal') }
    error = assert_raises(Classifier::NotFittedError) { classifier.classify_batch(batch, parallel: true) }

    assert_equal serial.message, error.message
    assert_equal :serial, Classifier::ParallelBatch.last_mode
    assert_ractor_count(1)
  end

  def test_non_string_raises_like_classify
    classifier = model
    texts = batch.dup.insert(500, 42)
    serial = assert_raises(NoMethodError) { classifier.classify(42) }
    error = assert_raises(NoMethodError) { classifier.classify_batch(texts, parallel: true) }

    assert_equal serial.message, error.message
  end

  def test_worker_error_is_raised_in_caller
    classifier = model(tokenizer: FAILING)
    texts = batch.dup.insert(700, 'boom')
    before = Ractor.count
    error = assert_raises(ArgumentError) { classifier.classify_batch(texts, parallel: true, workers: 4) }

    assert_equal 'boom text', error.message
    assert_ractor_count(before)
  end
end
