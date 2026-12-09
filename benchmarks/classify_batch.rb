#!/usr/bin/env ruby
# Times Bayes#classify_batch and LogisticRegression#classify_batch on the G4
# held-out test sets in three modes: serial, hybrid (the built-in stemming
# pipeline tokenizes in the caller, Ractors score), and full parallel (a
# Ractor-shareable tokenizer, so Ractors tokenize and score). It checks that
# every mode returns exactly the labels of #classify, document by document.
#
# It loads this repository's lib/ (not the published gem) and uses the
# repository's own bundle, from the repository root:
#
#   bundle exec rake compile
#   bundle exec ruby benchmarks/classify_batch.rb --data-dir benchmarks/data
#
# The data directory is the one run.rb downloads into (see README.md).
# Options: --datasets sms,20ng  --runs N  --workers 1,2,4,8  --seed N  --json PATH

require 'json'
require 'optparse'

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'classifier'
require_relative 'lib/g4/datasets'
require_relative 'lib/g4/environment'
require_relative 'lib/g4/metrics'
require_relative 'lib/g4/split'

loaded = $LOADED_FEATURES.find { |path| path.end_with?('/classifier.rb') }.to_s
abort "classifier loaded from #{loaded}, not this checkout" unless loaded.start_with?(File.expand_path('../lib', __dir__))

options = { datasets: %w[sms 20ng], runs: 5, workers: [1, 2, 4, 8], seed: 42,
            data_dir: File.join(__dir__, 'data'), json: nil }
OptionParser.new do |opts|
  opts.on('--datasets LIST', Array) { |v| options[:datasets] = v }
  opts.on('--runs N', Integer) { |v| options[:runs] = v }
  opts.on('--workers LIST', Array) { |v| options[:workers] = v.map { |w| Integer(w) } }
  opts.on('--seed N', Integer) { |v| options[:seed] = v }
  opts.on('--data-dir DIR') { |v| options[:data_dir] = v }
  opts.on('--json PATH') { |v| options[:json] = v }
end.parse!

# The stop words for WordTokenizer: a deeply frozen copy, because
# String::CORPUS_SKIP_WORDS is not Ractor-shareable.
STOP_WORDS = Ractor.make_shareable(Set.new(String::CORPUS_SKIP_WORDS.map(&:dup)))

# The Ractor-eligible tokenizer for the full-parallel mode: the built-in
# pipeline without stemming (fast-stemmer cannot run in a Ractor). Strip
# punctuation, split, lowercase, drop stop words and words under 3 letters.
# Its terms differ from the built-in pipeline's, so its accuracy differs too.
class WordTokenizer
  include Classifier::Tokenizer

  def initialize(shareable: true)
    @shareable = shareable
    @unfrozen = +'' unless shareable # an unfrozen ivar makes the object non-shareable (hybrid mode)
    freeze if shareable
  end

  def tokenize(text)
    text.gsub(/[^\w\s]/, '').split.filter_map do |word|
      word = word.downcase
      word unless word.length < 3 || STOP_WORDS.include?(word)
    end
  end
end

def clock
  Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

MODELS = { 'bayes' => Classifier::Bayes, 'logistic_regression' => Classifier::LogisticRegression }.freeze

def build(algorithm, labels, train, seed, tokenizer)
  model = MODELS.fetch(algorithm).new(*labels, tokenizer: tokenizer)
  train.each { |label, text| model.train(label, text) }
  return model unless algorithm == 'logistic_regression'

  Kernel.srand(seed) # LR's fit shuffles with Kernel#rand, as in run.rb
  model.fit
end

def without_ractors
  seams = Classifier::ParallelBatch.singleton_class
  seams.alias_method(:original_ractor_api, :ractor_api)
  seams.remove_method(:ractor_api)
  seams.define_method(:ractor_api) { nil }
  yield
ensure
  seams.remove_method(:ractor_api)
  seams.alias_method(:ractor_api, :original_ractor_api)
  seams.remove_method(:original_ractor_api)
end

def stats(values)
  sorted = values.sort
  { median: sorted[sorted.size / 2], min: sorted.first, max: sorted.last, runs: values }
end

# Times one configuration over +runs+ runs, checking labels and mode each time.
def measure(name, runs, expected, expected_mode)
  times = Array.new(runs) do
    started = clock
    labels = yield
    elapsed = clock - started
    raise "#{name}: labels differ from classify" unless labels == expected

    mode = Classifier::ParallelBatch.last_mode
    raise "#{name}: ran #{mode}, expected #{expected_mode}" unless mode == expected_mode

    elapsed
  end
  { config: name, mode: expected_mode, seconds: stats(times) }
end

# Maps the gem's category names back to the dataset's labels, as run.rb does.
def score(dataset, predicted)
  labels = dataset_labels(dataset)
  names = labels.to_h { |label| [label.to_s.prepare_category_name.to_s, label] }
  gold = dataset[:test].map(&:first)
  metrics = G4::Metrics.score(gold, predicted.map { |name| names[name] }, labels)
  spam = metrics[:per_class]['spam']
  { accuracy: metrics[:accuracy], macro_f1: metrics[:macro_f1], spam_f1: spam && spam[:f1],
    confusion: metrics[:confusion] }
end

# One timed configuration: which model, whose classify labels it must match,
# the mode it must run in, and the classify_batch arguments.
Config = Struct.new(:name, :model, :expected, :mode, :parallel, :workers)

SERIAL_CONFIGS = [
  ['built-in pipeline, serial', :builtin, :builtin, :serial, false],
  ['built-in pipeline, parallel: true without a usable Ractor (fallback)', :builtin, :builtin, :serial, :fallback],
  ['WordTokenizer, serial', :eligible, :eligible, :serial, false]
].freeze
PARALLEL_CONFIGS = [
  ['built-in pipeline, hybrid', :builtin, :builtin, :hybrid],
  ['WordTokenizer (non-shareable copy), hybrid', :eligible_hybrid, :eligible, :hybrid],
  ['WordTokenizer, full parallel', :eligible, :eligible,
   Classifier::ParallelBatch.full_parallel_supported? ? :full : :hybrid] # hybrid below Ruby 4.0
].freeze

def configurations(workers)
  serial = SERIAL_CONFIGS.map { |name, model, expected, mode, parallel| Config.new(name, model, expected, mode, parallel) }
  parallel = PARALLEL_CONFIGS.flat_map do |name, model, expected, mode|
    workers.map { |w| Config.new("#{name}, #{w} workers", model, expected, mode, true, w) }
  end
  serial + parallel
end

def timed_batch(model, texts, config)
  return without_ractors { model.classify_batch(texts, parallel: true) } if config.parallel == :fallback

  model.classify_batch(texts, parallel: config.parallel, workers: config.workers)
end

def snapshot_seconds(model, runs)
  times = Array.new(runs) do
    started = clock
    Ractor.make_shareable(model.send(:batch_snapshot))
    clock - started
  end
  stats(times)
end

def dataset_labels(dataset)
  dataset[:train].map(&:first).uniq.sort
end

def train_models(dataset, algorithm, seed)
  labels = dataset_labels(dataset)
  { builtin: nil, eligible: WordTokenizer.new, eligible_hybrid: WordTokenizer.new(shareable: false) }
    .transform_values { |tokenizer| build(algorithm, labels, dataset[:train], seed, tokenizer) }
end

def time_configurations(models, texts, expected, options)
  configurations(options[:workers]).map do |config|
    measure(config.name, options[:runs], expected[config.expected], config.mode) do
      timed_batch(models[config.model], texts, config)
    end
  end
end

def run_algorithm(dataset, algorithm, options)
  texts = dataset[:test].map(&:last)
  models = train_models(dataset, algorithm, options[:seed])
  warn "#{dataset[:name]} / #{algorithm}: #{texts.size} test texts, #{options[:runs]} runs per configuration"

  # The reference: #classify, one text at a time.
  expected = models.transform_values { |model| texts.map { |text| model.classify(text) } }
  raise 'non-shareable copy differs' unless expected[:eligible_hybrid] == expected[:eligible]

  # Warm up each path once (this also prints Ruby's one-time Ractor warning).
  models.each_value { |model| model.classify_batch(texts.first(300), parallel: true, workers: 2) }

  { algorithm: algorithm, test_size: texts.size, snapshot_seconds: snapshot_seconds(models[:builtin], options[:runs]),
    timings: time_configurations(models, texts, expected, options),
    accuracy: { builtin: score(dataset, expected[:builtin]), word_tokenizer: score(dataset, expected[:eligible]) } }
end

env = G4::Environment.capture(seed: options[:seed], classifier_source: 'checkout')
env[:git_sha] = G4::Environment.git('rev-parse', 'HEAD')
env[:ram_kb] = File.read('/proc/meminfo')[/^MemTotal:\s+(\d+)/, 1]&.to_i if File.exist?('/proc/meminfo')
env[:default_workers] = Classifier::ParallelBatch.default_workers
results = { environment: env, options: options.except(:data_dir, :json), datasets: [] }

datasets = []
datasets << G4::Datasets.sms(options[:data_dir], seed: options[:seed]) if options[:datasets].include?('sms')
datasets << G4::Datasets.newsgroups(options[:data_dir]) if options[:datasets].include?('20ng')
datasets.each do |dataset|
  results[:datasets] << { name: dataset[:name], split: dataset[:split],
                          results: %w[bayes logistic_regression].map { |a| run_algorithm(dataset, a, options) } }
end

File.write(options[:json], JSON.pretty_generate(results)) if options[:json]

puts "Ruby #{RUBY_DESCRIPTION}; #{env[:cpu]}; #{env[:cpus]} CPUs; RAM #{env[:ram_kb]} kB; #{env[:os]}; gem #{env[:git_sha]}"
results[:datasets].each do |dataset|
  dataset[:results].each do |result|
    puts
    puts "#{dataset[:name]} / #{result[:algorithm]} (#{result[:test_size]} texts, median of #{options[:runs]} runs, " \
         "snapshot #{format('%.4f', result[:snapshot_seconds][:median])} s)"
    puts '| Configuration | Mode | Median s | Min s | Max s |'
    puts '| --- | --- | --- | --- | --- |'
    result[:timings].each do |row|
      s = row[:seconds]
      puts "| #{row[:config]} | #{row[:mode]} | #{format('%.3f', s[:median])} | #{format('%.3f', s[:min])} | #{format('%.3f', s[:max])} |"
    end
    b = result[:accuracy][:builtin]
    w = result[:accuracy][:word_tokenizer]
    puts "Labels identical to classify in every mode. Built-in: accuracy #{b[:accuracy]}, macro-F1 #{b[:macro_f1]}" \
         "#{", spam F1 #{b[:spam_f1]}" if b[:spam_f1]}. WordTokenizer: accuracy #{w[:accuracy]}, macro-F1 #{w[:macro_f1]}" \
         "#{", spam F1 #{w[:spam_f1]}" if w[:spam_f1]}."
  end
end
