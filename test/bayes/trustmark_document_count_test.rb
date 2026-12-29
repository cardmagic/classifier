require_relative '../test_helper'

class TrustmarkDocumentCountTest < Minitest::Test
  def test_production_untrain_uses_the_contracted_transition
    classifier = Classifier::Bayes.new('Spam', 'Ham')
    calls = []
    classifier.define_singleton_method(:decrement_document_count) do |count|
      calls << count
      super(count)
    end

    classifier.train spam: 'buy cheap meds now'
    2.times { classifier.untrain spam: 'buy cheap meds now' }
    classifier.untrain ham: 'never trained'

    counts = classifier.instance_variable_get(:@category_counts)

    assert_equal [1, 0, 0], calls
    assert_equal 0, counts[:Spam]
    refute counts.key?(:Ham), 'zero transition should not insert an absent count'
  end

  def test_count_transition_preserves_legacy_negative_integer
    classifier = Classifier::Bayes.new('Spam')
    counts = classifier.instance_variable_get(:@category_counts)
    counts[:Spam] = -2
    classifier.untrain spam: 'word'

    assert_equal(-2, counts[:Spam])
  end

  def test_actual_single_and_batch_training_share_increment_and_reverse_counts
    classifier = Classifier::Bayes.new('Spam')
    calls = []
    classifier.define_singleton_method(:increment_document_count) do |count|
      calls << count
      super(count)
    end
    docs = ['buy cheap meds', 'buy shoes', 'buy fruit']
    classifier.train spam: docs.first
    classifier.train_batch(:spam, docs.drop(1), batch_size: 1)

    assert_equal [0, 1, 2], calls
    assert_equal 3, classifier.instance_variable_get(:@category_counts)[:Spam]
    docs.each { |doc| classifier.untrain spam: doc }

    assert_equal 0, classifier.instance_variable_get(:@category_counts)[:Spam]
  end

  def test_noninteger_legacy_document_count_is_rejected_without_changing_the_count
    classifier = Classifier::Bayes.new('Spam')
    counts = classifier.instance_variable_get(:@category_counts)
    counts[:Spam] = 2.5
    assert_raises(Trustmark::PreconditionError) { classifier.train spam: 'word' }
    assert_raises(Trustmark::PreconditionError) { classifier.untrain spam: 'word' }
    assert_in_delta(2.5, counts[:Spam])
  end
end
