require_relative '../classify_batch_helper'

# Verifies serial/hybrid/full parallel parity with Trustmark contracts and
# Z3-verified PartitionMath active across boundary worker counts.
class ParallelBatchTrustmarkParityTest < Minitest::Test
  include ClassifyBatchHelper

  def setup
    skip 'Trustmark is disabled in this process' unless Classifier.const_get(:Trustmark).enabled?
  end

  def test_bayes_and_lr_parallel_parity_across_boundary_worker_counts
    texts = batch(size: 260, seed: 20_261_229)

    bayes = Classifier::Bayes.new(:sports, :tech, :food, tokenizer: SHAREABLE)
    bayes.train(**training(per_topic: 25, seed: 19))

    lr = Classifier::LogisticRegression.new(:sports, :tech, :food, tokenizer: SHAREABLE, max_iterations: 20)
    lr.train(**training(per_topic: 25, seed: 19))
    lr.fit

    [bayes, lr].each do |model|
      serial = model.classify_batch(texts, parallel: false)

      assert_equal :serial, Classifier::ParallelBatch.last_mode
      [1, 2, 3, 7].each do |workers|
        parallel = model.classify_batch(texts, parallel: true, workers: workers)

        assert_equal serial, parallel, "#{model.class} parallel parity failed for workers=#{workers}"
        assert_equal expected_mode(:full), Classifier::ParallelBatch.last_mode
      end
    end
  end

  def test_parallel_batch_calls_proved_partition_math_helpers
    skip 'Ractor parallel path unavailable' unless Classifier::ParallelBatch.available?

    texts = batch(size: 260, seed: 20_261_229)
    bayes = Classifier::Bayes.new(:sports, :tech, :food, tokenizer: SHAREABLE)
    bayes.train(**training(per_topic: 25, seed: 19))

    bounded_calls = []
    slice_calls = []
    spying_on_private(Classifier::ParallelBatch, :bounded_worker_count, bounded_calls) do
      spying_on_private(Classifier::ParallelBatch::Workers, :slice_end_index, slice_calls) do
        bayes.classify_batch(texts, parallel: true, workers: 3)
      end
    end

    refute_empty bounded_calls
    refute_empty slice_calls
  end

  def test_bounded_worker_clamping_end_to_end_parity_without_excess_ractors
    skip 'Ractor parallel path unavailable' unless Classifier::ParallelBatch.available?

    small_texts = batch(size: 20, seed: 20_261_229).first(4)
    bayes = Classifier::Bayes.new(:sports, :tech, :food, tokenizer: SHAREABLE)
    bayes.train(**training(per_topic: 25, seed: 19))
    serial = bayes.classify_batch(small_texts, parallel: false)

    bounded_calls = []
    parallel = with_small_batch_parallel_eligible do
      spying_on_private(Classifier::ParallelBatch, :bounded_worker_count, bounded_calls) do
        bayes.classify_batch(small_texts, parallel: true, workers: 512)
      end
    end

    assert_equal serial, parallel
    assert_equal expected_mode(:full), Classifier::ParallelBatch.last_mode
    assert_includes bounded_calls, [512, 4]
  end

  private

  def with_small_batch_parallel_eligible
    singleton = Classifier::ParallelBatch.singleton_class
    singleton.alias_method(:orig_eligible_for_small_batch?, :eligible?)
    singleton.define_method(:eligible?) { |items| items.all?(String) && available? }
    singleton.send(:private, :eligible?)
    yield
  ensure
    singleton.alias_method(:eligible?, :orig_eligible_for_small_batch?)
    singleton.send(:private, :eligible?)
    singleton.remove_method(:orig_eligible_for_small_batch?)
  end

  def spying_on_private(owner, name, calls)
    singleton = owner.singleton_class
    original = :"spied_priv_#{name}"
    singleton.alias_method(original, name)
    singleton.define_method(name) do |*args|
      calls << args
      send(original, *args)
    end
    singleton.send(:private, name)
    yield
  ensure
    singleton.alias_method(name, original)
    singleton.send(:private, name)
    singleton.remove_method(original)
  end
end
