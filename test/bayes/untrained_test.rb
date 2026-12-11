require_relative '../test_helper'

class BayesUntrainedTest < Minitest::Test
  MESSAGE = 'Bayes classifier has no training data. Train at least one document.'.freeze
  SPAM = 'buy cheap meds now'.freeze
  HAM = 'hello friend meeting'.freeze

  def test_new_model_raises_not_fitted
    assert_not_fitted Classifier::Bayes.new('Spam', 'Ham')
  end

  def test_new_single_category_model_raises_not_fitted
    assert_not_fitted Classifier::Bayes.new('Spam')
  end

  def test_model_emptied_by_untrain_raises_not_fitted
    classifier = trained_model
    classifier.untrain(spam: SPAM, ham: HAM)

    assert_not_fitted classifier
  end

  def test_model_emptied_by_dynamic_untrain_raises_not_fitted
    classifier = trained_model
    classifier.untrain_spam SPAM
    classifier.untrain_ham HAM

    assert_not_fitted classifier
  end

  def test_new_model_untrained_with_text_it_never_learned_raises_not_fitted
    classifier = Classifier::Bayes.new('Spam', 'Ham')
    classifier.untrain(spam: SPAM)

    assert_not_fitted classifier
    assert_raises(Classifier::NotFittedError) { classifier.classify_batch(['hello world']) }
  end

  def test_reset_model_raises_not_fitted
    classifier = trained_model
    classifier.categories.each do |category|
      classifier.remove_category(category)
      classifier.add_category(category)
    end

    assert_equal %w[Spam Ham], classifier.categories
    assert_not_fitted classifier
  end

  def test_untrained_model_loaded_from_json_raises_not_fitted
    json = Classifier::Bayes.new('Spam', 'Ham').to_json

    assert_not_fitted Classifier::Bayes.from_json(json)
  end

  def test_untrained_model_loaded_from_marshal_raises_not_fitted
    dump = Marshal.dump(Classifier::Bayes.new('Spam', 'Ham'))

    assert_not_fitted Marshal.load(dump)
  end

  def test_not_fitted_error_is_a_classifier_error
    error = assert_raises(Classifier::Error) { Classifier::Bayes.new('Spam', 'Ham').classify('hello world') }

    assert_kind_of Classifier::NotFittedError, error
  end

  def test_training_after_untrained_error_classifies
    classifier = Classifier::Bayes.new('Spam', 'Ham')

    assert_raises(Classifier::NotFittedError) { classifier.classify('hello world') }

    classifier.train(spam: SPAM, ham: HAM)

    assert_equal 'Ham', classifier.classify('hello friend')
  end

  def test_one_trained_category_next_to_an_empty_one_is_unchanged
    classifier = Classifier::Bayes.new('Spam', 'Ham')
    classifier.train(spam: SPAM)
    scores = classifier.classifications('hello world')

    assert_in_delta(-3.58351893845611, scores['Spam'], 1e-12)
    assert_equal(-Float::INFINITY, scores['Ham'])
    assert_equal 'Spam', classifier.classify('hello world')
  end

  def test_empty_and_whitespace_input_on_trained_model_is_unchanged
    classifier = trained_model

    ['', "  \t\n "].each do |text|
      scores = classifier.classifications(text)

      assert_in_delta Math.log(0.5), scores['Spam'], 1e-12
      assert_in_delta Math.log(0.5), scores['Ham'], 1e-12
      assert_equal 'Spam', classifier.classify(text)
    end
  end

  def test_no_categories_still_raises_no_classifications_available
    assert_no_classifications Classifier::Bayes.new
  end

  def test_all_categories_removed_still_raises_no_classifications_available
    classifier = trained_model
    classifier.remove_category('Spam')
    classifier.remove_category('Ham')

    assert_no_classifications classifier
  end

  private

  def trained_model
    classifier = Classifier::Bayes.new('Spam', 'Ham')
    classifier.train(spam: SPAM, ham: HAM)
    classifier
  end

  def assert_not_fitted(classifier)
    %i[classifications classify].each do |method|
      error = assert_raises(Classifier::NotFittedError, method.to_s) { classifier.public_send(method, 'hello world') }

      assert_equal MESSAGE, error.message
    end
  end

  def assert_no_classifications(classifier)
    assert_empty classifier.classifications('hello world')
    error = assert_raises(StandardError) { classifier.classify('hello world') }

    refute_kind_of Classifier::NotFittedError, error
    assert_equal 'No classifications available', error.message
  end
end
