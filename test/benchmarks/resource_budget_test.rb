require 'digest'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require_relative '../../benchmarks/resource_budget'

class ResourceBudgetTest < Minitest::Test
  EXPECTED_CORPUS_DIGEST = 'ccc33055d2cf08a3a03d786762326a73cc2e6fa75354ce4c19c550072a8962bc'.freeze
  # Runs the script's main block with fixed measurements by replacing
  # Open3.capture3 before the script is required, so the exit path is tested
  # without running the full benchmark.
  SCRIPT_HARNESS = <<~RUBY.freeze
    require 'json'
    require 'open3'
    payload = JSON.parse(ARGV.shift, symbolize_names: true)
    fake_status = Struct.new(:exitstatus) do
      def success? = true
    end
    Open3.define_singleton_method(:capture3) { |*| [JSON.generate(payload), '', fake_status.new(0)] }
    script = ARGV.shift
    ARGV.clear
    $PROGRAM_NAME = script
    require script
  RUBY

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
    assert_includes result.violations, 'training allocations: 1001 exceeds ceiling 1000'
    assert_includes result.violations, 'training time: 0.110 s exceeds ceiling 0.100 s'
    assert_includes result.violations, 'classification allocations: 501 exceeds ceiling 500'
    assert_includes result.violations, 'classification time: 0.060 s exceeds ceiling 0.050 s'
  end

  def test_run_returns_zero_and_prints_pass_when_within_budget
    status = nil
    out, = capture_io do
      status = with_stubbed_measurement(within_budget_run_results) { ResourceBudget.run }
    end

    assert_equal 0, status
    assert_includes out, 'PASS'
    refute_includes out, 'FAIL'
    refute_includes out, 'Resource budget exceeded:'
  end

  def test_run_returns_one_and_lists_violations_when_over_budget
    allocation_ceiling = ResourceBudget::CEILINGS[:training][:allocations]
    time_ceiling = ResourceBudget::CEILINGS[:classification][:seconds]
    status = nil
    out, = capture_io do
      status = with_stubbed_measurement(over_budget_run_results) { ResourceBudget.run }
    end

    assert_equal 1, status
    assert_includes out, 'FAIL'
    assert_includes out, 'Resource budget exceeded:'
    assert_includes out, "training allocations: #{allocation_ceiling + 1} exceeds ceiling #{allocation_ceiling}"
    assert_includes out, format(
      'classification time: %<actual>.3f s exceeds ceiling %<ceiling>.3f s',
      actual: time_ceiling + 0.001,
      ceiling: time_ceiling
    )
  end

  def test_script_exits_with_the_status_run_returns
    allocation_ceiling = ResourceBudget::CEILINGS[:training][:allocations]
    passing_out, passing_err, passing_status = run_script_with_results(within_budget_run_results)
    failing_out, failing_err, failing_status = run_script_with_results(over_budget_run_results)

    assert_equal 0, passing_status.exitstatus, passing_err
    assert_includes passing_out, 'PASS'
    assert_equal 1, failing_status.exitstatus, failing_err
    assert_includes failing_out, 'Resource budget exceeded:'
    assert_includes failing_out, "training allocations: #{allocation_ceiling + 1} exceeds ceiling #{allocation_ceiling}"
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

  def script_path
    File.expand_path('../../benchmarks/resource_budget.rb', __dir__)
  end

  def within_budget_run_results
    fixed_run_results
  end

  def over_budget_run_results
    fixed_run_results(
      training: { allocations: ResourceBudget::CEILINGS[:training][:allocations] + 1, seconds: 0.001 },
      classification: { allocations: 100, seconds: ResourceBudget::CEILINGS[:classification][:seconds] + 0.001 }
    )
  end

  def fixed_run_results(training: {}, classification: {})
    {
      environment: {
        ruby: 'ruby test',
        os: 'test os',
        cpus: 1,
        stemmer_backend: 'ruby',
        packed_inference_available: false
      },
      repetitions: ResourceBudget::REPETITIONS,
      training: { allocations: 100, seconds: 0.001 }.merge(training),
      classification: { allocations: 100, seconds: 0.001 }.merge(classification)
    }
  end

  def with_stubbed_measurement(results)
    original = ResourceBudget.method(:measure_in_subprocess)
    ResourceBudget.define_singleton_method(:measure_in_subprocess) { results }
    yield
  ensure
    ResourceBudget.define_singleton_method(:measure_in_subprocess, original)
  end

  def run_script_with_results(results)
    Open3.capture3(RbConfig.ruby, '-e', SCRIPT_HARNESS, JSON.generate(results), script_path)
  end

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
