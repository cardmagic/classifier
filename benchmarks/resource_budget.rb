#!/usr/bin/env ruby
# Measures Bayes training and classification resource use on a fixed synthetic
# SMS-style corpus and checks the results against allocation and time ceilings.
#
# Run from the repository root:
#
#   bundle exec ruby -Ilib benchmarks/resource_budget.rb
#
# Default ceilings are calibrated for the compiled native stemmer on Ruby 4.0.10
# (arm64-darwin27) with packed inference. Ruby 3.4 on Linux uses a separate
# allocation ceiling set calibrated on GitHub ubuntu-latest runners. Run
# `bundle exec rake compile` first.
# The script prints the measured and ceiling values and exits 1 when any phase
# exceeds a ceiling. `bundle exec ruby -Ilib benchmarks/resource_budget.rb
# --measure` prints the raw measurements as JSON. That mode sets
# CLASSIFIER_TRUSTMARK=0 itself before Classifier loads, overriding any other
# value, and aborts when Classifier was already loaded with contracts enabled.
#
# The default budget run measures in a child Ruby process with
# CLASSIFIER_TRUSTMARK=0 set before Classifier is loaded, so it measures the
# default consumer path with no test helper and no coverage tool. Loading this
# file as a library does not run the benchmark.

require 'etc'
require 'json'
require 'open3'
require 'rbconfig'

module ResourceBudget # rubocop:disable Metrics/ModuleLength
  SEED = 20_261_229
  TRAINING_DOCUMENTS = 500
  CLASSIFICATION_DOCUMENTS = 200
  REPETITIONS = 5

  PHASES = %i[training classification].freeze

  HAM_TEMPLATES = [
    'Hi, are we still on for %s %s?',
    'Can you call me %s about %s?',
    'Sorry I missed you %s, maybe %s.',
    'Thanks for %s, see you %s.',
    'Please remember to pick up %s %s.',
    'Good morning, are you free for %s %s?'
  ].freeze
  SPAM_TEMPLATES = [
    'URGENT: you have won %s %s, claim it now!',
    'FREE %s today only, text now to claim %s.',
    'Congratulations, you are selected for %s %s. Reply now.',
    'Limited offer: %s %s bonus, hurry and claim now.',
    'Win %s voucher today, text STOP to claim %s.',
    'Guaranteed %s deal, claim your %s bonus now.'
  ].freeze

  HAM_PHRASES = [
    'lunch tomorrow', 'the meeting', 'a coffee', 'dinner tonight',
    'the weekend', 'a call', 'this morning', 'the movie', 'some groceries',
    'the keys', 'my sister', 'after work', 'this afternoon', 'next week'
  ].freeze
  SPAM_PHRASES = [
    'cash prize', 'free ringtone', 'urgent offer', 'bonus voucher',
    'gift card', 'a new phone', 'free minutes', 'credit top up',
    'special deal', 'mystery shopper', 'limited time', 'exclusive reward',
    'guaranteed win', 'big cash'
  ].freeze

  # Allocation ceilings are the maximum observed allocation count across local
  # runs plus 25 percent, rounded up. Time ceilings are five times the maximum
  # observed local median, rounded up to whole milliseconds. Baselines were
  # collected on Ruby 4.0.10, arm64-darwin27, Apple M2 Ultra with the native
  # stemmer and packed inference available. Training: maximum local run of
  # 22_127 allocations and maximum median of 14.94 ms. Classification (200
  # documents split between classify and classifications): 15 local runs
  # observed at most 11_414 allocations and a 3.86 ms median.
  CEILINGS = {
    training: { allocations: 27_659, seconds: 0.075 },
    classification: { allocations: 14_268, seconds: 0.020 }
  }.freeze

  # Ruby 3.4 on Linux. Five `--measure` runs on a GitHub ubuntu-latest runner
  # (Ruby 3.4.13, x86_64-linux) observed at most 46_108 training allocations
  # and 21_180 classification allocations. Allocation ceilings are those
  # maxima plus 25 percent, rounded up. Time ceilings stay at the default
  # values: the same runs had maximum medians of 12.55 ms training and
  # 5.92 ms classification, both under the default time ceilings.
  RUBY_3_4_LINUX_CEILINGS = {
    training: { allocations: 57_635, seconds: 0.075 },
    classification: { allocations: 26_475, seconds: 0.020 }
  }.freeze

  Result = Struct.new(:violations) do
    def pass?
      violations.empty?
    end
  end

  module_function

  def build_corpus(seed: SEED)
    rng = Random.new(seed)
    training = Array.new(TRAINING_DOCUMENTS) do |index|
      label = index.even? ? :ham : :spam
      [label, message(rng, label)]
    end
    classification = Array.new(CLASSIFICATION_DOCUMENTS) do |index|
      message(rng, index.even? ? :ham : :spam)
    end
    { training: training, classification: classification }
  end

  def message(rng, label)
    templates = label == :ham ? HAM_TEMPLATES : SPAM_TEMPLATES
    phrases = label == :ham ? HAM_PHRASES : SPAM_PHRASES
    template = templates[rng.rand(templates.size)]
    slots = Array.new(template.scan('%s').size) { phrases[rng.rand(phrases.size)] }
    format(template, *slots)
  end

  def ceilings_for(environment)
    version = environment[:ruby_version].to_s
    platform = environment[:platform].to_s
    return RUBY_3_4_LINUX_CEILINGS if version.start_with?('3.4') && platform.include?('linux')

    CEILINGS
  end

  def check(measurements, ceilings = CEILINGS)
    violations = []
    PHASES.each do |phase|
      measured = measurements.fetch(phase)
      ceiling = ceilings.fetch(phase)
      if measured.fetch(:allocations) > ceiling.fetch(:allocations)
        violations << "#{phase} allocations: #{measured[:allocations]} exceeds ceiling #{ceiling[:allocations]}"
      end
      next unless measured.fetch(:seconds) > ceiling.fetch(:seconds)

      violations << format('%<phase>s time: %<actual>.3f s exceeds ceiling %<ceiling>.3f s',
                           phase: phase, actual: measured[:seconds], ceiling: ceiling[:seconds])
    end
    Result.new(violations)
  end

  def run
    results = measure_in_subprocess
    require_native_stemmer!(results.fetch(:environment))
    measurements = PHASES.to_h do |phase|
      [phase, { allocations: results.fetch(phase).fetch(:allocations), seconds: results.fetch(phase).fetch(:seconds) }]
    end
    ceilings = ceilings_for(results.fetch(:environment))
    result = check(measurements, ceilings)
    print_report(results, result, ceilings)
    result.pass? ? 0 : 1
  end

  def require_native_stemmer!(environment)
    backend = environment.fetch(:stemmer_backend)
    return if backend == 'native'

    abort "resource budget ceilings require the native stemmer; current stemmer backend is #{backend}. " \
          'Run `bundle exec rake compile` first, and unset CLASSIFIER_PURE_RUBY_STEMMER if it is set.'
  end

  # The budget measures the default consumer path, so `--measure` sets
  # CLASSIFIER_TRUSTMARK=0 itself before Classifier loads. Setting the variable
  # after Classifier loaded under another value would not undo the contracts,
  # so report the documented diagnostic in that case.
  def measure_cli
    enable_consumer_mode
    puts JSON.generate(measure)
  end

  def enable_consumer_mode
    abort 'CLASSIFIER_TRUSTMARK=0 must be set before loading Classifier' if contracts_enabled?

    ENV['CLASSIFIER_TRUSTMARK'] = '0'
  end

  # Classifier records its own load-time trustmark state, which the host app's
  # Trustmark runtime toggle does not change. Setting the variable after
  # Classifier loaded with contracts enabled would leave them active.
  def contracts_enabled?
    return false if Object.autoload?(:Classifier)
    return false unless defined?(::Classifier) == 'constant' && ::Classifier.is_a?(Module) &&
                        ::Classifier.const_defined?(:Trustmark, false)

    ::Classifier.const_get(:Trustmark).enabled?
  end

  def measure_in_subprocess
    lib = File.expand_path('../lib', __dir__)
    script = File.expand_path(__FILE__)
    stdout, stderr, status = Open3.capture3({ 'CLASSIFIER_TRUSTMARK' => '0' },
                                            RbConfig.ruby, '-I', lib, script, '--measure')
    unless status.success?
      reason = status.exitstatus ? "exit #{status.exitstatus}" : "signal #{status.termsig}"
      abort "measurement process failed (#{reason}):\n#{stderr}"
    end

    JSON.parse(stdout, symbolize_names: true)
  end

  def measure
    abort 'CLASSIFIER_TRUSTMARK=0 must be set before loading Classifier' unless ENV['CLASSIFIER_TRUSTMARK'] == '0'

    require_checkout_classifier
    corpus = build_corpus
    environment = capture_environment
    runs = measure_repetitions(corpus)
    {
      environment: environment,
      repetitions: REPETITIONS,
      training: summarize(runs[:training]),
      classification: summarize(runs[:classification])
    }
  end

  def require_checkout_classifier
    lib = File.expand_path('../lib', __dir__)
    $LOAD_PATH.unshift(lib)
    require 'classifier'
    verify_loaded_classifier(lib)
  end

  def verify_loaded_classifier(lib)
    loaded = $LOADED_FEATURES.find { |path| path.end_with?('/classifier.rb') }.to_s
    expected = File.join(File.expand_path(lib), 'classifier.rb')
    raise "classifier loaded from #{loaded}, not this checkout" unless File.expand_path(loaded) == expected
  end

  def capture_environment
    {
      ruby: RUBY_DESCRIPTION,
      ruby_version: RUBY_VERSION,
      platform: RUBY_PLATFORM,
      os: Etc.uname.values_at(:sysname, :release, :machine).join(' '),
      cpus: Etc.nprocessors,
      stemmer_backend: Classifier::Stemmer.backend.to_s,
      packed_inference_available: packed_inference_available?
    }
  end

  def packed_inference_available?
    gem 'packed_arena', Classifier::Bayes::PackedInference::PACKED_ARENA_VERSION
    require 'packed_arena'
    true
  rescue LoadError
    false
  end

  def measure_repetitions(corpus)
    warm_up(corpus)
    training_runs = []
    classification_runs = []
    REPETITIONS.times do
      model = nil
      allocations, seconds = measure_work do
        model = Classifier::Bayes.new(:ham, :spam)
        corpus[:training].each { |label, text| model.train(label, text) }
      end
      training_runs << { allocations: allocations, seconds: seconds }
      allocations, seconds = measure_work { classify_documents(model, corpus[:classification]) }
      classification_runs << { allocations: allocations, seconds: seconds }
    end
    { training: training_runs, classification: classification_runs }
  end

  def warm_up(corpus)
    model = Classifier::Bayes.new(:ham, :spam)
    corpus[:training].each { |label, text| model.train(label, text) }
    classify_documents(model, corpus[:classification])
  end

  # classify delegates to classifications, so the fixed documents are split
  # between the two public entry points and every document is classified once.
  def classify_documents(model, documents)
    half = documents.size / 2
    documents[0...half].each { |text| model.classify(text) }
    documents[half..].each { |text| model.classifications(text) }
  end

  def measure_work
    before = GC.stat(:total_allocated_objects)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    [GC.stat(:total_allocated_objects) - before, elapsed]
  end

  def summarize(runs)
    allocations = runs.map { |run| run[:allocations] }
    seconds = runs.map { |run| run[:seconds] }
    {
      allocations: median(allocations),
      allocations_max: allocations.max,
      allocations_runs: allocations,
      seconds: median(seconds),
      seconds_max: seconds.max,
      seconds_runs: seconds
    }
  end

  def median(values)
    sorted = values.sort
    sorted[sorted.size / 2]
  end

  def print_report(results, result, ceilings = CEILINGS)
    print_environment(results)
    print_measurements(results, ceilings)
    return if result.pass?

    puts
    puts 'Resource budget exceeded:'
    result.violations.each { |violation| puts "  #{violation}" }
  end

  def print_environment(results)
    env = results.fetch(:environment)
    puts "Ruby: #{env[:ruby]}"
    puts "OS: #{env[:os]}; #{env[:cpus]} CPUs"
    puts "Stemmer backend: #{env[:stemmer_backend]}"
    puts "Packed inference available: #{env[:packed_inference_available]}"
    puts "Repetitions: #{results[:repetitions]} (median after warm-up)"
    puts
  end

  def print_measurements(results, ceilings)
    print_header
    PHASES.each do |phase|
      print_measurement_row(phase, results.fetch(phase), ceilings.fetch(phase))
    end
  end

  def print_header
    puts 'Phase                   Allocations  Allocation ceiling          Time ms  Time ceiling ms   Status'
  end

  def print_measurement_row(phase, measured, ceiling)
    status = within_budget?(measured, ceiling) ? 'PASS' : 'FAIL'
    puts format('%<phase>-15s %<allocations>19d %<allocation_ceiling>19d %<time>16.1f %<time_ceiling>16.1f %<status>8s',
                phase: phase, allocations: measured[:allocations], allocation_ceiling: ceiling[:allocations],
                time: measured[:seconds] * 1000, time_ceiling: ceiling[:seconds] * 1000, status: status)
  end

  def within_budget?(measured, ceiling)
    measured[:allocations] <= ceiling[:allocations] && measured[:seconds] <= ceiling[:seconds]
  end
end

if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
  if ARGV == ['--measure']
    ResourceBudget.measure_cli
  else
    exit ResourceBudget.run
  end
end
