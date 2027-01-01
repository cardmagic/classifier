require 'digest'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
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

  def test_default_ceilings_keep_the_ruby_4_0_10_values
    assert_equal({ allocations: 27_659, seconds: 0.075 }, ResourceBudget::CEILINGS[:training])
    assert_equal({ allocations: 14_268, seconds: 0.020 }, ResourceBudget::CEILINGS[:classification])
  end

  def test_ceilings_for_ruby_3_4_linux_uses_the_linux_allocation_ceilings
    ceilings = ResourceBudget.ceilings_for(ruby_version: '3.4.13', platform: 'x86_64-linux')

    assert_equal ResourceBudget::RUBY_3_4_LINUX_CEILINGS, ceilings
    assert_equal 57_635, ceilings[:training][:allocations]
    assert_equal 26_475, ceilings[:classification][:allocations]
    assert_equal ResourceBudget::CEILINGS[:training][:seconds], ceilings[:training][:seconds]
    assert_equal ResourceBudget::CEILINGS[:classification][:seconds], ceilings[:classification][:seconds]
  end

  def test_ceilings_for_other_environments_keeps_the_default_ceilings
    assert_equal ResourceBudget::CEILINGS,
                 ResourceBudget.ceilings_for(ruby_version: '4.0.10', platform: 'arm64-darwin27')
    assert_equal ResourceBudget::CEILINGS,
                 ResourceBudget.ceilings_for(ruby_version: '3.4.13', platform: 'arm64-darwin')
    assert_equal ResourceBudget::CEILINGS,
                 ResourceBudget.ceilings_for(ruby_version: '3.3.0', platform: 'x86_64-linux')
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

  def test_run_uses_linux_ruby_3_4_ceilings_for_that_environment
    results = fixed_run_results(
      training: { allocations: ResourceBudget::CEILINGS[:training][:allocations] + 1, seconds: 0.001 }
    )
    results[:environment][:ruby_version] = '3.4.13'
    results[:environment][:platform] = 'x86_64-linux'
    status = nil
    out, = capture_io do
      status = with_stubbed_measurement(results) { ResourceBudget.run }
    end

    assert_equal 0, status
    assert_includes out, 'PASS'
    assert_includes out, ResourceBudget::RUBY_3_4_LINUX_CEILINGS[:training][:allocations].to_s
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

  def test_run_aborts_with_a_diagnostic_when_the_stemmer_is_not_native
    _, err = capture_io do
      assert_raises(SystemExit) do
        with_stubbed_measurement(fixed_run_results(stemmer_backend: 'ruby')) { ResourceBudget.run }
      end
    end

    assert_includes err, 'require the native stemmer'
    assert_includes err, 'bundle exec rake compile'
    assert_includes err, 'CLASSIFIER_PURE_RUBY_STEMMER'
  end

  def test_measure_aborts_without_the_trustmark_contract
    original = ENV.fetch('CLASSIFIER_TRUSTMARK', nil)
    ENV['CLASSIFIER_TRUSTMARK'] = '1'
    _, err = capture_io do
      assert_raises(SystemExit) { ResourceBudget.measure }
    end

    assert_includes err, 'CLASSIFIER_TRUSTMARK=0 must be set before loading Classifier'
  ensure
    ENV['CLASSIFIER_TRUSTMARK'] = original
  end

  def test_verify_loaded_classifier_rejects_a_classifier_from_another_path
    original_features = $LOADED_FEATURES.dup
    $LOADED_FEATURES.unshift('/elsewhere/lib/classifier.rb')

    error = assert_raises(RuntimeError) { ResourceBudget.verify_loaded_classifier('/expected/lib') }

    assert_includes error.message, 'classifier loaded from /elsewhere/lib/classifier.rb, not this checkout'

    $LOADED_FEATURES.replace(original_features)
    $LOADED_FEATURES.unshift('/expected/libevil/classifier.rb')

    error = assert_raises(RuntimeError) { ResourceBudget.verify_loaded_classifier('/expected/lib') }

    assert_includes error.message, 'classifier loaded from /expected/libevil/classifier.rb, not this checkout'
  ensure
    $LOADED_FEATURES.replace(original_features)
  end

  def test_verify_loaded_classifier_accepts_the_checkout_path
    original_features = $LOADED_FEATURES.dup
    $LOADED_FEATURES.unshift('/expected/lib/classifier.rb')

    assert_nil ResourceBudget.verify_loaded_classifier('/expected/lib')
  ensure
    $LOADED_FEATURES.replace(original_features)
  end

  def test_median_returns_the_middle_value
    assert_equal 3, ResourceBudget.median([5, 1, 3])
    assert_equal 3, ResourceBudget.median([4, 1, 3, 2])
  end

  def test_summarize_reports_the_median_and_spread_of_repetitions
    runs = [
      { allocations: 10, seconds: 0.1 },
      { allocations: 30, seconds: 0.3 },
      { allocations: 20, seconds: 0.2 }
    ]
    summary = ResourceBudget.summarize(runs)

    assert_equal 20, summary[:allocations]
    assert_equal 30, summary[:allocations_max]
    assert_equal [10, 30, 20], summary[:allocations_runs]
    assert_in_delta 0.2, summary[:seconds]
    assert_in_delta 0.3, summary[:seconds_max]
    assert_equal [0.1, 0.3, 0.2], summary[:seconds_runs]
  end

  def test_within_budget_matches_the_printed_status_at_exact_ceilings
    ceiling = { allocations: 1_000, seconds: 0.1 }
    at_ceiling = { allocations: 1_000, seconds: 0.1 }
    over_allocations = { allocations: 1_001, seconds: 0.1 }
    over_time = { allocations: 1_000, seconds: 0.101 }

    assert ResourceBudget.within_budget?(at_ceiling, ceiling)
    refute ResourceBudget.within_budget?(over_allocations, ceiling)
    refute ResourceBudget.within_budget?(over_time, ceiling)

    passing_out, = capture_io { ResourceBudget.print_measurement_row(:training, at_ceiling, ceiling) }
    failing_out, = capture_io { ResourceBudget.print_measurement_row(:training, over_time, ceiling) }

    assert_includes passing_out, 'PASS'
    assert_includes failing_out, 'FAIL'
  end

  def test_measure_in_subprocess_aborts_when_the_child_fails
    failed_status = Struct.new(:exitstatus) do
      def success? = false
    end.new(1)
    original = Open3.method(:capture3)
    Open3.define_singleton_method(:capture3) { |*| ['', 'boom', failed_status] }
    _, err = capture_io do
      assert_raises(SystemExit) { ResourceBudget.measure_in_subprocess }
    end

    assert_includes err, 'measurement process failed (exit 1)'
    assert_includes err, 'boom'
  ensure
    Open3.define_singleton_method(:capture3, original)
  end

  def test_measure_in_subprocess_reports_a_signal_when_the_child_is_killed
    killed_status = Struct.new(:termsig) do
      def exitstatus = nil
      def success? = false
    end.new(9)
    original = Open3.method(:capture3)
    Open3.define_singleton_method(:capture3) { |*| ['', '', killed_status] }
    _, err = capture_io do
      assert_raises(SystemExit) { ResourceBudget.measure_in_subprocess }
    end

    assert_includes err, 'measurement process failed (signal 9)'
  ensure
    Open3.define_singleton_method(:capture3, original)
  end

  def test_classification_documents_use_both_entry_points_without_repeating_documents
    calls = []
    model = Object.new
    model.define_singleton_method(:classify) { |text| calls << [:classify, text] }
    model.define_singleton_method(:classifications) { |text| calls << [:classifications, text] }
    documents = %w[first second third fourth fifth]

    ResourceBudget.classify_documents(model, documents)

    classifies = calls.count { |method, _text| method == :classify }
    classifications = calls.count { |method, _text| method == :classifications }

    assert_equal documents, calls.map(&:last)
    assert_equal 2, classifies
    assert_equal 3, classifications
    assert_equal calls.size, calls.map(&:last).uniq.size
  end

  def test_measure_flag_prints_measurements_as_json
    out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '0' },
                                      RbConfig.ruby, '-I', lib_path, script_path, '--measure')

    assert_predicate status, :success?, err
    payload = JSON.parse(out, symbolize_names: true)

    assert_equal %i[classification environment repetitions training], payload.keys.sort
    assert_equal ResourceBudget::REPETITIONS, payload[:repetitions]
    ResourceBudget::PHASES.each do |phase|
      summary = payload.fetch(phase)
      allocation_runs = summary.fetch(:allocations_runs)
      second_runs = summary.fetch(:seconds_runs)

      assert_kind_of Integer, summary[:allocations]
      assert_kind_of Float, summary[:seconds]
      assert_equal ResourceBudget::REPETITIONS, allocation_runs.size
      assert_equal ResourceBudget::REPETITIONS, second_runs.size
      assert_equal allocation_runs.max, summary[:allocations_max]
      assert_equal ResourceBudget.median(allocation_runs), summary[:allocations]
      assert_in_delta second_runs.max, summary[:seconds_max]
    end
  end

  def test_measure_flag_sets_the_trustmark_variable_when_it_is_unset
    out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => nil },
                                      RbConfig.ruby, '-I', lib_path, script_path, '--measure')

    assert_predicate status, :success?, err
    payload = JSON.parse(out, symbolize_names: true)

    assert_equal %i[classification environment repetitions training], payload.keys.sort
    assert_equal ResourceBudget::REPETITIONS, payload[:repetitions]
  end

  def test_measure_flag_overrides_a_nonzero_trustmark_variable
    out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '1' },
                                      RbConfig.ruby, '-I', lib_path, script_path, '--measure')

    assert_predicate status, :success?, err
    payload = JSON.parse(out, symbolize_names: true)

    assert_equal %i[classification environment repetitions training], payload.keys.sort
  end

  def test_measure_flag_sets_the_trustmark_variable_before_classifier_loads
    probe = <<~RUBY
      at_exit do
        loaded = defined?(Classifier)
        enabled = loaded && Classifier.const_get(:Trustmark).enabled?
        abort 'contracts were enabled while Classifier loaded' if enabled
        abort 'classifier was not loaded' unless loaded
      end
    RUBY
    with_preload(probe) do |preload|
      out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '1' },
                                        RbConfig.ruby, '-I', lib_path, '-r', preload, script_path, '--measure')

      assert_predicate status, :success?, err
      payload = JSON.parse(out, symbolize_names: true)

      assert_equal %i[classification environment repetitions training], payload.keys.sort
    end
  end

  def test_measure_flag_allows_an_enabled_trustmark_runtime_the_app_loaded
    out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => nil },
                                      RbConfig.ruby, '-I', lib_path, '-rclassifier', '-rtrustmark',
                                      script_path, '--measure')

    assert_predicate status, :success?, err
    payload = JSON.parse(out, symbolize_names: true)

    assert_equal %i[classification environment repetitions training], payload.keys.sort
  end

  def test_measure_flag_aborts_when_contracts_stay_enabled_after_a_global_disable
    with_preload("require 'classifier'\n::Trustmark.disable!\n") do |preload|
      out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '1' },
                                        RbConfig.ruby, '-I', lib_path, '-r', preload, script_path, '--measure')

      assert_equal 1, status.exitstatus, out
      assert_includes err, 'CLASSIFIER_TRUSTMARK=0 must be set before loading Classifier'
    end
  end

  def test_measure_flag_aborts_when_contracts_were_enabled_even_if_the_variable_is_now_zero
    with_preload("require 'classifier'\nENV['CLASSIFIER_TRUSTMARK'] = '0'\n") do |preload|
      out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '1' },
                                        RbConfig.ruby, '-I', lib_path, '-r', preload, script_path, '--measure')

      assert_equal 1, status.exitstatus, out
      assert_includes err, 'CLASSIFIER_TRUSTMARK=0 must be set before loading Classifier'
    end
  end

  def test_measure_flag_aborts_when_contracts_were_loaded_before_the_classifier
    out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '1' },
                                      RbConfig.ruby, '-I', lib_path, '-rclassifier/contracts',
                                      script_path, '--measure')

    assert_equal 1, status.exitstatus, out
    assert_includes err, 'CLASSIFIER_TRUSTMARK=0 must be set before loading Classifier'
  end

  def test_measure_flag_still_sets_the_trustmark_when_classifier_was_already_loaded_in_consumer_mode
    out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => nil },
                                      RbConfig.ruby, '-I', lib_path, '-rclassifier', script_path, '--measure')

    assert_predicate status, :success?, err
    payload = JSON.parse(out, symbolize_names: true)

    assert_equal %i[classification environment repetitions training], payload.keys.sort
  end

  def test_measure_flag_aborts_when_classifier_was_preloaded_with_contracts_enabled
    out, err, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '1' },
                                      RbConfig.ruby, '-I', lib_path, '-rclassifier', script_path, '--measure')

    assert_equal 1, status.exitstatus, out
    assert_includes err, 'CLASSIFIER_TRUSTMARK=0 must be set before loading Classifier'
  end

  def test_script_aborts_with_a_diagnostic_without_the_native_stemmer
    out, err, status = Open3.capture3({ 'CLASSIFIER_PURE_RUBY_STEMMER' => 'true' },
                                      RbConfig.ruby, '-I', lib_path, script_path)

    assert_equal 1, status.exitstatus, out
    assert_includes err, 'require the native stemmer'
    assert_includes err, 'bundle exec rake compile'
    assert_includes err, 'CLASSIFIER_PURE_RUBY_STEMMER'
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

  def lib_path
    File.expand_path('../../lib', __dir__)
  end

  def with_preload(source)
    Dir.mktmpdir('resource_budget_preload') do |dir|
      path = File.join(dir, 'preload.rb')
      File.write(path, source)
      yield path
    end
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

  def fixed_run_results(training: {}, classification: {}, stemmer_backend: 'native')
    {
      environment: {
        ruby: 'ruby test',
        os: 'test os',
        cpus: 1,
        stemmer_backend: stemmer_backend,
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
