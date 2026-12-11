#!/usr/bin/env ruby
# G4 accuracy baseline for the published classifier gem.
#
#   cd benchmarks && bundle install && bundle exec ruby run.rb
#
# See README.md for the protocol, data sources, and options.

require 'json'
require 'optparse'
require 'bundler/setup'

require_relative 'lib/g4/datasets'
require_relative 'lib/g4/environment'
require_relative 'lib/g4/report'
require_relative 'lib/g4/runner'
require_relative 'lib/g4/source'
require_relative 'lib/g4/tokenizer_option'

EXPECTED_VERSION = '3.0.0'.freeze
ROOT = __dir__
CHECKOUT_LIB = File.expand_path('../lib', ROOT)

options = { seed: 42, datasets: %w[sms 20ng], algorithms: G4::Models::ALL.keys, lsi_train_cap: 500,
            lsi_scaling: [250, 500, 1000], cv_folds: 5, classifier_source: 'rubygems',
            data_dir: File.join(ROOT, 'data'), out_dir: File.join(ROOT, 'results') }
OptionParser.new do |opts|
  opts.on('--seed N', Integer) { |v| options[:seed] = v }
  opts.on('--datasets LIST', Array, 'sms,20ng') { |v| options[:datasets] = v }
  opts.on('--algorithms LIST', Array, 'bayes,logistic_regression,lsi') { |v| options[:algorithms] = v }
  opts.on('--lsi-train-cap N', Integer, 'Stratified LSI training sample size (0 = no cap)') do |v|
    options[:lsi_train_cap] = v.zero? ? nil : v
  end
  opts.on('--lsi-scaling LIST', Array, 'SMS sample sizes to time LSI build_index on (none = skip)') do |v|
    options[:lsi_scaling] = v == ['none'] ? [] : v.map { |s| Integer(s) }
  end
  opts.on('--load-checkout', "Load classifier from this repository's lib/ (branch comparisons only)") do
    options[:classifier_source] = 'checkout'
  end
  opts.on('--tokenizer NAME', 'default or ngram:MIN-MAX; needs --load-checkout') { |v| options[:tokenizer] = v }
  opts.on('--calibration', 'Add ECE, Brier, and reliability bins for the held-out test set') do
    options[:calibration] = true
  end
  opts.on('--data-dir DIR') { |v| options[:data_dir] = v }
  opts.on('--out-dir DIR') { |v| options[:out_dir] = v }
end.parse!

checkout = options[:classifier_source] == 'checkout'
if options.key?(:tokenizer)
  abort '--tokenizer needs --load-checkout: the published-gem run measures default settings only' unless checkout
  error = G4::TokenizerOption.error(options[:tokenizer])
  abort error if error
end
$LOAD_PATH.unshift(CHECKOUT_LIB) if checkout
require 'classifier'

if checkout
  error = G4::Source.checkout_error(CHECKOUT_LIB, features: $LOADED_FEATURES, backend: Classifier::LSI.backend)
  abort error if error
else
  # The published gem must be what is loaded: version 3.0.0 from a RubyGems
  # source, and not this checkout's lib/ (a path or git source would be).
  spec = Gem.loaded_specs.fetch('classifier')
  abort "Expected classifier #{EXPECTED_VERSION}, loaded #{spec.version}" unless spec.version.to_s == EXPECTED_VERSION
  abort "classifier comes from #{spec.source}, not RubyGems" if spec.respond_to?(:source) && !spec.source.is_a?(Bundler::Source::Rubygems)
  loaded = $LOADED_FEATURES.find { |path| path.end_with?('/classifier.rb') }.to_s
  if File.expand_path(spec.full_gem_path) == File.expand_path('..', ROOT) || !loaded.start_with?(spec.full_gem_path)
    abort "classifier loaded from #{loaded}, not the published gem at #{spec.full_gem_path}"
  end
end

model_options = G4::TokenizerOption.model_options(options[:tokenizer])

# Rows and terms a full-size LSI index would need, measured, not estimated.
# With --tokenizer the terms are the tokenizer's, as LSI would index them.
def lsi_matrix_size(train, tokenizer)
  terms = train.each_with_object({}) do |(_, text), seen|
    words = tokenizer ? Classifier::Tokenizer.term_counts(tokenizer, text) : text.clean_word_hash
    words.each_key { |w| seen[w] = true }
  end
  cells = terms.size * train.size
  { documents: train.size, terms: terms.size, dense_cells: cells, dense_float64_bytes: cells * 8 }
end

runner = G4::Runner.new(seed: options[:seed], lsi_train_cap: options[:lsi_train_cap], cv_folds: options[:cv_folds],
                        model_options: model_options, calibration: options[:calibration] && G4::Calibration)
results = { environment: G4::Environment.capture(seed: options[:seed], classifier_source: options[:classifier_source],
                                                 tokenizer: options[:tokenizer]),
            options: options.except(:data_dir, :out_dir), datasets: [] }
lsi = options[:algorithms].include?('lsi')
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

if options[:datasets].include?('sms')
  sms = G4::Datasets.sms(options[:data_dir], seed: options[:seed])
  entry = sms.except(:train, :test).merge(
    train_size: sms[:train].size, test_size: sms[:test].size,
    duplicate_texts_across_split: (sms[:train].map(&:last) & sms[:test].map(&:last)).size,
    lsi_full_matrix: lsi && lsi_matrix_size(sms[:train], model_options[:tokenizer]),
    results: runner.run(sms, options[:algorithms], cross_validate: true)
  )
  entry[:lsi_scaling] = runner.lsi_scaling(sms[:train], options[:lsi_scaling]) if lsi && options[:lsi_scaling].any?
  results[:datasets] << entry
end

if options[:datasets].include?('20ng')
  news = G4::Datasets.newsgroups(options[:data_dir])
  results[:datasets] << news.except(:train, :test).merge(
    train_size: news[:train].size, test_size: news[:test].size,
    lsi_full_matrix: lsi && lsi_matrix_size(news[:train], model_options[:tokenizer]),
    results: runner.run(news, options[:algorithms])
  )
end

results[:environment][:total_seconds] = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
stem = File.join(options[:out_dir], G4::Source.file_stem(results[:environment], options))
FileUtils.mkdir_p(options[:out_dir])
File.write("#{stem}.json", "#{JSON.pretty_generate(results)}\n")
File.write("#{stem}.md", G4::Report.markdown(results))
puts "Wrote #{stem}.json and #{stem}.md"
