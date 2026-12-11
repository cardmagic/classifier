require_relative '../classify_batch_helper'

class BayesClassifyBatchTest < Minitest::Test
  include ClassifyBatchHelper

  # Twin categories trained on the same texts score exactly alike, so
  # every text they win is a tie, broken toward the first category.
  def model(tokenizer: nil)
    classifier = Classifier::Bayes.new(:twin_a, :twin_b, :sports, :tech, :food, tokenizer: tokenizer)
    data = training
    classifier.train(twin_a: data[:sports], twin_b: data[:sports], tech: data[:tech], food: data[:food])
    classifier.train(sports: data[:sports].first(10))
    classifier
  end

  def test_batch_includes_ties
    classifier = model(tokenizer: SHAREABLE)
    tied = batch.count do |text|
      scores = classifier.classifications(text).values
      scores.count(scores.max) > 1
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
  end

  def test_hybrid_matches_serial_with_non_shareable_tokenizer
    assert_batch_matches(model(tokenizer: MutableTokenizer.new), batch, :hybrid)
  end

  def test_hybrid_matches_serial_with_shareable_tokenizer_that_fails_the_probe
    assert Ractor.shareable?(Classifier::Tokenizer::Default.new)
    assert_batch_matches(model(tokenizer: Classifier::Tokenizer::Default.new), batch, :hybrid)
    assert_batch_matches(model(tokenizer: Classifier::Tokenizer::NGram.new(range: [1, 2])), batch, :hybrid)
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

    classifier = Class.new(Classifier::Bayes) do
      def batch_snapshot = super&.merge(native: Classifier::Linalg::Vector.alloc(2))
    end.new(:sports, :tech)
    classifier.train(sports: training[:sports], tech: training[:tech])

    assert_serial_batch(classifier, batch)
  end

  def test_serial_for_small_batch
    assert_serial_batch(model(tokenizer: SHAREABLE), batch.first(Classifier::ParallelBatch::MIN_PARALLEL_BATCH - 1))
  end

  def test_serial_when_subclass_overrides_classify
    classifier = Class.new(Classifier::Bayes) { def classify(text) = text.empty? ? 'Empty' : super }.new(:sports, :tech)
    classifier.train(sports: training[:sports], tech: training[:tech])

    assert_serial_batch(classifier, batch)
  end

  def test_serial_when_subclass_overrides_a_scoring_helper
    classifier = Class.new(Classifier::Bayes) do
      private

      def cached_vocab_size = super + 1_000
    end.new(:sports, :tech)
    classifier.train(sports: training[:sports], tech: training[:tech])

    assert_serial_batch(classifier, batch)
  end

  def test_tokenizer_that_modifies_its_argument
    assert_mutating_tokenizer_matches(model(tokenizer: MUTATING))
  end

  def test_empty_batch
    assert_empty model.classify_batch([], parallel: true)
    assert_empty model.classify_batch([])
  end

  def test_no_categories_raises_like_classify
    classifier = Classifier::Bayes.new
    serial = assert_raises(StandardError) { classifier.classify('hello') }
    error = assert_raises(StandardError) { classifier.classify_batch(batch, parallel: true) }

    assert_equal serial.message, error.message
    assert_ractor_count(1)
  end

  def test_untrained_raises_not_fitted_before_any_worker
    classifier = Classifier::Bayes.new(:sports, :tech, tokenizer: SHAREABLE)
    serial = assert_raises(Classifier::NotFittedError) { classifier.classify('goal') }
    runs = []
    error = spying_on(Classifier::ParallelBatch::Workers, :run, runs) do
      assert_raises(Classifier::NotFittedError) { classifier.classify_batch(batch, parallel: true) }
    end

    assert_equal serial.message, error.message
    assert_raises(Classifier::NotFittedError) { classifier.classify_batch(batch) }
    assert_empty runs, 'a worker started'
    assert_equal :serial, Classifier::ParallelBatch.last_mode
    assert_ractor_count(1)
  end

  def test_untrained_empty_batch_returns_empty
    assert_empty Classifier::Bayes.new(:sports, :tech).classify_batch([], parallel: true)
  end

  def test_non_string_raises_like_classify
    classifier = model
    texts = batch.dup.insert(500, nil)
    serial = assert_raises(NoMethodError) { classifier.classify(nil) }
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

  def test_invalid_workers
    assert_raises(ArgumentError) { model.classify_batch(batch, parallel: true, workers: 0) }
    assert_raises(ArgumentError) { model.classify_batch(batch, workers: 'two') }
  end

  def test_snapshot_is_a_frozen_copy
    classifier = model
    snapshot = classifier.send(:batch_snapshot)
    classifier.train(food: 'pasta pasta pasta')

    refute_equal classifier.send(:batch_snapshot), snapshot
    assert Ractor.shareable?(Ractor.make_shareable(snapshot))
  end
end
