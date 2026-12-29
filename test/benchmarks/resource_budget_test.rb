require 'digest'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require_relative '../../benchmarks/resource_budget'

class ResourceBudgetTest < Minitest::Test
  EXPECTED_CORPUS_DIGEST = 'ccc33055d2cf08a3a03d786762326a73cc2e6fa75354ce4c19c550072a8962bc'.freeze

  def test_corpus_is_deterministic
    first = ResourceBudget.build_corpus
    second = ResourceBudget.build_corpus

    assert_equal first, second
    assert_equal EXPECTED_CORPUS_DIGEST, Digest::SHA256.hexdigest(JSON.generate(first))
  end

  def test_corpus_has_the_documented_shapes_and_labels
    corpus = ResourceBudget.build_corpus
    training = corpus[:training]
    ham_count = training.count { |label, _text| label == :ham }
    spam_count = training.count { |label, _text| label == :spam }
    training_valid = training.all? { |label, text| %i[ham spam].include?(label) && text.is_a?(String) && !text.empty? }
    classification_valid = corpus[:classification].all? { |text| text.is_a?(String) && !text.empty? }

    assert_equal ResourceBudget::TRAINING_DOCUMENTS, training.size
    assert_equal ResourceBudget::CLASSIFICATION_DOCUMENTS, corpus[:classification].size
    assert_equal 250, ham_count
    assert_equal 250, spam_count
    assert training_valid
    assert classification_valid
  end

  def test_all_four_ceilings_are_positive
    ResourceBudget::PHASES.each do |phase|
      ceiling = ResourceBudget::CEILINGS.fetch(phase)

      assert_operator ceiling[:allocations], :>, 0
      assert_operator ceiling[:seconds], :>, 0
    end
  end

  def test_check_passes_when_measurements_are_within_ceilings
    result = ResourceBudget.check(passing_measurements, test_ceilings)

    assert_predicate result, :pass?
    assert_empty result.violations
  end

  def test_check_passes_when_measurements_match_ceilings
    measurements = {
      training: { allocations: test_ceilings[:training][:allocations], seconds: test_ceilings[:training][:seconds] },
      classification: {
        allocations: test_ceilings[:classification][:allocations], seconds: test_ceilings[:classification][:seconds]
      }
    }
    result = ResourceBudget.check(measurements, test_ceilings)

    assert_predicate result, :pass?
  end

  def test_check_reports_a_training_allocation_overage
    measurements = passing_measurements
    measurements[:training][:allocations] = 1_001
    result = ResourceBudget.check(measurements, test_ceilings)

    refute_predicate result, :pass?
    assert_equal 1, result.violations.size
    assert_includes result.violations.first, 'training allocations'
    assert_includes result.violations.first, '1001'
    assert_includes result.violations.first, '1000'
  end

  def test_check_reports_a_classification_time_overage
    measurements = passing_measurements
    measurements[:classification][:seconds] = 0.06
    result = ResourceBudget.check(measurements, test_ceilings)

    refute_predicate result, :pass?
    assert_equal 1, result.violations.size
    assert_includes result.violations.first, 'classification time'
  end

  def test_check_reports_a_violation_for_each_exceeded_ceiling
    measurements = {
      training: { allocations: 1_001, seconds: 0.11 },
      classification: { allocations: 501, seconds: 0.06 }
    }
    result = ResourceBudget.check(measurements, test_ceilings)

    assert_equal 4, result.violations.size
  end

  def test_loading_the_script_does_not_run_the_benchmark
    script = File.expand_path('../../benchmarks/resource_budget.rb', __dir__)
    classifier_loaded = '$LOADED_FEATURES.any? { |path| path.end_with?("/lib/classifier.rb") }'
    command = "require #{script.inspect}; abort 'classifier loaded' if #{classifier_loaded}; puts 'loaded'"
    out, err, status = Open3.capture3(RbConfig.ruby, '-e', command)

    assert_predicate status, :success?, err
    assert_equal "loaded\n", out
  end

  private

  def passing_measurements
    {
      training: { allocations: 900, seconds: 0.09 },
      classification: { allocations: 400, seconds: 0.04 }
    }
  end

  def test_ceilings
    {
      training: { allocations: 1_000, seconds: 0.1 },
      classification: { allocations: 500, seconds: 0.05 }
    }
  end
end
