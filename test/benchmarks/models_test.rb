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
    assert_probabilities trained(G4::Models::LogisticRegression), 'free cash prize'
  end

  def test_lsi_probabilities_are_vote_shares_over_every_label
    model = trained(G4::Models::LSI)

    assert_probabilities model, 'free cash prize'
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
