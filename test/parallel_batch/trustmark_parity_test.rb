require_relative '../classify_batch_helper'

# Verifies serial/hybrid/full parallel parity with Trustmark contracts and
# Z3-verified PartitionMath active across boundary worker counts.
class ParallelBatchTrustmarkParityTest < Minitest::Test
  include ClassifyBatchHelper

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
      [1, 2, 3, 7, 512].each do |workers|
        parallel = model.classify_batch(texts, parallel: true, workers: workers)

        assert_equal serial, parallel, "#{model.class} parallel parity failed for workers=#{workers}"
        assert_equal expected_mode(:full), Classifier::ParallelBatch.last_mode
      end
    end
  end
end
