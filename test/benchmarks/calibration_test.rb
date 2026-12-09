require 'minitest/autorun'
require_relative '../../benchmarks/lib/g4/calibration'

class CalibrationTest < Minitest::Test
  LABELS = %w[A B].freeze

  def test_scores_the_hand_computed_fixture
    calibration = G4::Calibration.score(%w[A A B B], %w[A A A B], fixture_probabilities, LABELS)
    counts = calibration[:reliability].map { |bin| bin[:count] }

    assert_equal 10, calibration[:bins]
    assert_equal 4, calibration[:n]
    assert_in_delta 0.325, calibration[:ece], 1e-12
    assert_in_delta 0.355, calibration[:brier], 1e-12
    assert_equal [0, 0, 0, 0, 0, 0, 1, 1, 1, 1], counts
  end

  def test_reliability_rows_give_range_mean_confidence_and_accuracy
    reliability = G4::Calibration.score(%w[A A B B], %w[A A A B], fixture_probabilities, LABELS)[:reliability]

    assert_equal({ lower: 0.7, upper: 0.8, count: 1, mean_confidence: 0.75, accuracy: 0.0 }, reliability[7])
    assert_equal({ lower: 0.0, upper: 0.1, count: 0, mean_confidence: nil, accuracy: nil }, reliability[0])
    assert_in_delta 1.0, reliability[9][:upper]
  end

  def test_confidence_one_lands_in_the_last_bin_and_zero_in_the_first
    assert_equal 9, G4::Calibration.bin_index(1.0)
    assert_equal 0, G4::Calibration.bin_index(0.0)
  end

  def test_perfect_one_hot_predictions_have_zero_error
    probabilities = [{ 'A' => 1.0, 'B' => 0.0 }, { 'A' => 0.0, 'B' => 1.0 }]

    calibration = G4::Calibration.score(%w[A B], %w[A B], probabilities, LABELS)

    assert_equal [2], calibration[:reliability].map { |bin| bin[:count] }.reject(&:zero?)
    assert_in_delta 1.0, calibration[:reliability][9][:accuracy]
    assert_in_delta 0.0, calibration[:ece]
    assert_in_delta 0.0, calibration[:brier]
  end

  def test_rows_without_probabilities_are_counted_and_left_out
    probabilities = [{ 'A' => 0.95, 'B' => 0.05 }, nil, nil]

    calibration = G4::Calibration.score(%w[A B A], ['A', 'A', nil], probabilities, LABELS)

    assert_equal 1, calibration[:n]
    assert_equal 2, calibration[:no_probability]
    assert_in_delta 0.05, calibration[:ece], 1e-12
    assert_in_delta 0.005, calibration[:brier], 1e-12
  end

  def test_reports_no_error_values_when_no_row_has_probabilities
    calibration = G4::Calibration.score(%w[A], [nil], [nil], LABELS)

    assert_equal 0, calibration[:n]
    assert_nil calibration[:ece]
    assert_nil calibration[:brier]
  end

  def test_counts_a_top_label_below_the_highest_probability
    probabilities = [{ 'A' => 0.4, 'B' => 0.6 }, { 'A' => 0.5, 'B' => 0.5 }]

    calibration = G4::Calibration.score(%w[A A], %w[A A], probabilities, LABELS)

    assert_equal 1, calibration[:top_label_not_argmax]
  end

  def test_bayes_softmax_sums_to_one_and_ignores_a_constant_shift
    scores = { 'A' => -12.5, 'B' => -14.0, 'C' => -20.25 }
    shifted = scores.transform_values { |score| score + 1000.0 }

    probabilities = G4::Calibration.softmax(scores)

    assert_in_delta 1.0, probabilities.values.sum, 1e-12
    probabilities.each { |label, p| assert_in_delta p, G4::Calibration.softmax(shifted)[label], 1e-12 }
    assert_operator probabilities['A'], :>, probabilities['B']
  end

  def test_lsi_vote_share_gives_zero_to_labels_without_votes
    shares = G4::Calibration.vote_share({ 'A' => 0.6, 'B' => 0.2 }, %w[A B C])

    assert_in_delta 0.75, shares['A'], 1e-12
    assert_in_delta 0.25, shares['B'], 1e-12
    assert_in_delta 0.0, shares.fetch('C')
  end

  def test_lsi_vote_share_has_no_probability_when_votes_sum_to_zero
    assert_nil G4::Calibration.vote_share({}, LABELS)
    assert_nil G4::Calibration.vote_share({ 'A' => 0.0 }, LABELS)
  end

  private

  def fixture_probabilities
    [[0.95, 0.05], [0.65, 0.35], [0.75, 0.25], [0.15, 0.85]].map { |pair| LABELS.zip(pair).to_h }
  end
end
