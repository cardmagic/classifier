require 'minitest/autorun'
require_relative '../test_helper'
require_relative '../../benchmarks/lib/g4/models'

class ModelsTest < Minitest::Test
  LABELS = %w[ham spam_offer].freeze
  ROWS = [['ham', 'lunch at noon with the team today'], ['ham', 'see you at the team meeting'],
          ['spam_offer', 'win free cash prize now'], ['spam_offer', 'claim your free prize cash']].freeze

  def test_bayes_probabilities_are_the_softmax_of_its_log_scores_by_dataset_label
    model = trained(G4::Models::Bayes)
    expected = G4::Calibration.softmax(model_scores(model)).transform_keys { |name| name == 'Ham' ? 'ham' : 'spam_offer' }

    assert_probabilities model, 'free cash prize'
    expected.each { |label, p| assert_in_delta p, model.predict_proba('free cash prize')[label], 1e-12 }
  end

  def test_logistic_regression_probabilities_come_from_the_model
    model = trained(G4::Models::LogisticRegression)

    assert_probabilities model, 'free cash prize'
    model.instance_variable_get(:@model).define_singleton_method(:probabilities) do |_text|
      { 'Ham' => 0.3, 'Spam offer' => 0.7 }
    end

    assert_equal({ 'ham' => 0.3, 'spam_offer' => 0.7 }, model.predict_proba('free cash prize'))
  end

  def test_lsi_probabilities_are_vote_shares_over_every_label
    model = trained(G4::Models::LSI)
    votes = model.instance_variable_get(:@model).vote('free cash prize')

    assert_probabilities model, 'free cash prize'
    LABELS.each do |label|
      assert_in_delta votes.fetch(label, 0.0) / votes.values.sum, model.predict_proba('free cash prize')[label], 1e-12
    end
  end

  private

  def trained(adapter)
    model = adapter.new(LABELS, 42)
    model.train(ROWS)
    model
  end

  def model_scores(model)
    model.instance_variable_get(:@model).classifications('free cash prize')
  end

  def assert_probabilities(model, text)
    probabilities = model.predict_proba(text)

    assert_equal LABELS, probabilities.keys.sort
    assert_in_delta 1.0, probabilities.values.sum, 1e-12
    assert_equal model.predict(text), probabilities.max_by { |_, p| p }.first
  end
end
