require 'bundler/setup'
require 'fileutils'
require 'json'

# Compare three Naive Bayes implementations on the SMS Spam corpus:
#
#   1. Classifier::Bayes from this checkout, default settings.
#   2. ClassifierReborn::Bayes from the classifier-reborn gem pinned in Gemfile.
#   3. A hand-rolled multinomial NB in lib/handrolled_nb.rb.
#
# Run from benchmarks/ with:  bundle exec ruby compare_naive_bayes.rb
#
# The script downloads and checksums the corpus, trains every model on the same
# seeded stratified 80/20 split, scores the held-out test set, and writes JSON
# and Markdown results into results/. Accuracy, spam precision/recall/F1, and
# LOC are deterministic (seeded split, deterministic models); wall-clock times
# vary between runs.
#
# Naive Bayes is pure Ruby and never touches the LSI matrix backend, so the run
# forces the pure-Ruby backend. That keeps the checkout free of native-extension
# path questions and changes no Bayes number.
ENV['NATIVE_VECTOR'] = 'true'

ROOT = __dir__
CHECKOUT_LIB = File.expand_path('../lib', ROOT)
DATA_DIR = File.join(ROOT, 'data')
OUT_DIR = File.join(ROOT, 'results')
SEED = 42
LABELS = %w[ham spam].freeze
CHECKOUT_BAYES_RB = File.expand_path('../lib/classifier/bayes.rb', ROOT)
HANDROLLED_NB_RB = File.join(ROOT, 'lib', 'handrolled_nb.rb')

# classifier comes from this checkout, not the 3.0.0 gem pinned in Gemfile.
$LOAD_PATH.unshift(CHECKOUT_LIB)
require 'classifier'

require_relative 'lib/g4/datasets'
require_relative 'lib/g4/environment'
require_relative 'lib/g4/metrics'
require_relative 'lib/g4/source'
require_relative 'lib/g4/split'
require_relative 'lib/handrolled_nb'
require 'classifier-reborn'

REBORN_BAYES_RB = File.join(Gem.loaded_specs['classifier-reborn'].full_gem_path,
                            'lib', 'classifier-reborn', 'bayes.rb')

checkout_error = G4::Source.checkout_error(CHECKOUT_LIB, features: $LOADED_FEATURES,
                                                         backend: Classifier::LSI.backend)
abort checkout_error if checkout_error

# Wraps the three Naive Bayes implementations behind one train/predict
# interface so the driver can time and score them identically. kind selects the
# implementation:
#
#   :classifier  Classifier::Bayes from this checkout
#   :reborn      ClassifierReborn::Bayes from the pinned gem
#   :handrolled  HandrolledNaiveBayes from lib/handrolled_nb.rb
#
# The two Bayes libraries return prepared category names from classify (spam ->
# :Spam -> "Spam"), so a name map converts them back to the gold labels. The
# hand-rolled model returns gold labels directly.
class NbModel
  def initialize(kind, labels)
    @kind = kind
    @names = name_map(kind, labels)
    @model = build_model(kind, labels)
  end

  def train(rows)
    if @kind == :handrolled
      @model.train(rows)
    else
      rows.each { |label, text| @model.train(label, text) }
    end
    self
  end

  def predict(text)
    return @model.predict(text) if @kind == :handrolled

    @names[@model.classify(text)]
  end

  private

  def name_map(kind, labels)
    case kind
    when :classifier then labels.to_h { |l| [l.to_s.prepare_category_name.to_s, l] }
    when :reborn then labels.to_h { |l| [ClassifierReborn::CategoryNamer.prepare_name(l).to_s, l] }
    end
  end

  def build_model(kind, labels)
    case kind
    when :classifier then Classifier::Bayes.new(*labels)
    when :reborn then ClassifierReborn::Bayes.new(*labels)
    when :handrolled then HandrolledNaiveBayes.new(labels)
    end
  end
end

# Non-blank, non-comment line count of a source file. A line is a comment when
# its first non-whitespace character is "#". Returns nil when the file is absent.
def count_loc(path)
  return nil unless path && File.exist?(path)

  File.readlines(path, encoding: 'UTF-8').count do |line|
    stripped = line.strip
    !stripped.empty? && !stripped.start_with?('#')
  end
end

# Trains one implementation on the training split, predicts the test split, and
# returns wall-clock timing plus scored metrics.
def evaluate(kind, train_rows, test_rows)
  model = NbModel.new(kind, LABELS)
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  model.train(train_rows)
  train_seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  predicted = test_rows.map { |_label, text| model.predict(text) }
  predict_seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  score = G4::Metrics.score(test_rows.map(&:first), predicted, LABELS)
  {
    'train_seconds' => train_seconds.round(3),
    'predict_seconds' => predict_seconds.round(3),
    'predict_ms_per_message' => (predict_seconds / test_rows.size * 1000).round(3)
  }.merge(scored(score))
end

def scored(score)
  spam = score[:per_class]['spam']
  {
    'accuracy' => score[:accuracy].round(4),
    'macro_f1' => score[:macro_f1].round(4),
    'spam_precision' => spam[:precision].round(4),
    'spam_recall' => spam[:recall].round(4),
    'spam_f1' => spam[:f1].round(4),
    'confusion' => score[:confusion],
    'unclassified' => score[:unclassified]
  }
end

def fmt(value)
  value.nil? ? 'not counted' : value.to_s
end

def md_table(headers, rows)
  lines = ["| #{headers.join(' | ')} |", "| #{headers.map { '---' }.join(' | ')} |"]
  rows.each { |row| lines << "| #{row.join(' | ')} |" }
  lines.join("\n")
end

def md_title(results)
  <<~MD
    # Naive Bayes comparison - #{results['run_date']}

    Measured by `benchmarks/compare_naive_bayes.rb`: three Naive Bayes implementations on the
    SMS Spam corpus. Numbers come from one run on the machine in Environment; they are not a
    benchmark suite.
  MD
end

def md_environment(results)
  env = results['environment']
  dataset = results['dataset']
  reborn = results['implementations'].find { |i| i['key'] == 'classifier_reborn' }['version']
  cpu = env['cpu']
  cpu_label = cpu ? "#{cpu} (#{env['cpus']} CPUs)" : "#{env['cpus']} CPUs"
  rows = [
    ['Date', env['date']],
    ['Ruby', env['ruby']],
    ['classifier', "#{env['classifier_gem']} (this checkout)"],
    ['classifier-reborn', reborn],
    ['LSI backend', env['lsi_backend']],
    ['OS', env['os']],
    ['CPU', cpu_label],
    ['Split', dataset['split']]
  ]
  "## Environment\n\n#{md_table(%w[Field Value], rows)}"
end

def md_dataset(results)
  d = results['dataset']
  <<~MD
    ## Dataset

    SMS Spam (`#{d['name']}`) from #{d['source']}, archive SHA-256
    `#{d['archive_sha256']}`. #{d['train_messages']} training and #{d['test_messages']}
    held-out test messages.
  MD
end

def md_results(results)
  headers = ['Implementation', 'Accuracy', 'Spam P', 'Spam R', 'Spam F1',
             'Train (s)', 'Predict (ms/msg)', 'LOC']
  rows = results['implementations'].map do |m|
    [m['name'], fmt(m['accuracy']), fmt(m['spam_precision']), fmt(m['spam_recall']),
     fmt(m['spam_f1']), fmt(m['train_seconds']), fmt(m['predict_ms_per_message']),
     fmt(m.dig('loc', 'count'))]
  end
  "## Results\n\n#{md_table(headers, rows)}"
end

def md_implementations(results)
  details = results['implementations'].map do |m|
    [
      "### #{m['name']}",
      '',
      "- Version: #{fmt(m['version'])}",
      "- Source: #{m['source']}",
      "- Tokenization: #{m['tokenizer']}",
      "- Smoothing: #{m['smoothing']}",
      "- LOC: #{fmt(m.dig('loc', 'count'))} (#{m.dig('loc', 'file')})",
      ''
    ].join("\n")
  end
  "## Implementations\n\n#{details.join("\n")}"
end

def md_confusions(results)
  cols = LABELS + ['(none)']
  tables = results['implementations'].map do |m|
    rows = LABELS.map { |g| [g] + cols.map { |p| m['confusion'][g][p] } }
    ["### #{m['name']}", '', md_table(['gold \\ predicted', *cols], rows), ''].join("\n")
  end
  "## Confusion matrices\n\n#{tables.join("\n")}"
end

NOTES = [
  'LOC counts non-blank, non-comment lines of each primary Bayes source file; gem counts are partial.',
  'Implementations tokenize differently, so accuracy is not a pure algorithm comparison.',
  'Timings are wall-clock and vary; accuracy, spam P/R/F1, and LOC are deterministic.',
  'The hand-rolled NB uses Laplace add-one smoothing; the gems use library defaults.'
].freeze

def md_notes
  "## How to read this\n\n#{NOTES.map { |note| "- #{note}" }.join("\n")}"
end

def markdown_report(results)
  sections = [md_title(results), md_environment(results), md_dataset(results), md_results(results),
              md_implementations(results), md_confusions(results), md_notes]
  body = sections.map(&:rstrip).join("\n\n")
  "#{body}\n"
end

def impl_classifier(train_rows, test_rows)
  {
    'name' => 'classifier (checkout)', 'key' => 'classifier_checkout',
    'version' => Classifier::VERSION, 'source' => 'this checkout (lib/)',
    'tokenizer' => 'Classifier::Bayes default (word_hash: stemmed word frequencies, stopwords filtered)',
    'smoothing' => 'Classifier::Bayes library default',
    'loc' => { 'count' => count_loc(CHECKOUT_BAYES_RB), 'file' => 'lib/classifier/bayes.rb' }
  }.merge(evaluate(:classifier, train_rows, test_rows))
end

def impl_reborn(train_rows, test_rows)
  {
    'name' => 'classifier-reborn', 'key' => 'classifier_reborn',
    'version' => Gem.loaded_specs['classifier-reborn'].version.to_s, 'source' => 'rubygems (pinned gem)',
    'tokenizer' => 'ClassifierReborn::Bayes default (word tokenizer, fast-stemmer stemming)',
    'smoothing' => 'ClassifierReborn::Bayes library default',
    'loc' => { 'count' => count_loc(REBORN_BAYES_RB), 'file' => 'lib/classifier-reborn/bayes.rb' }
  }.merge(evaluate(:reborn, train_rows, test_rows))
end

def impl_handrolled(train_rows, test_rows)
  {
    'name' => 'hand-rolled NB', 'key' => 'hand_rolled',
    'version' => nil, 'source' => 'benchmarks/lib/handrolled_nb.rb (this repository)',
    'tokenizer' => 'downcase + scan(/[a-z]+/); no stemming, no stop-word removal',
    'smoothing' => 'Laplace add-one: P(w|c) = (count(w,c) + 1) / (total_words(c) + vocabulary_size)',
    'loc' => { 'count' => count_loc(HANDROLLED_NB_RB), 'file' => 'benchmarks/lib/handrolled_nb.rb' }
  }.merge(evaluate(:handrolled, train_rows, test_rows))
end

def build_results(env, dataset, train_rows, test_rows)
  {
    'benchmark' => 'naive_bayes_comparison',
    'run_date' => Time.now.utc.strftime('%Y-%m-%d'),
    'dataset' => {
      'name' => dataset[:name], 'source' => dataset[:source], 'archive_sha256' => dataset[:archive_sha256],
      'split' => dataset[:split], 'train_messages' => train_rows.size, 'test_messages' => test_rows.size
    },
    # classifier_gem_path is a local machine path and results are committed to a
    # public repository, so it is stripped here. classifier_source and
    # classifier_gem already record where classifier came from.
    'environment' => env.except(:classifier_gem_path).transform_keys(&:to_s),
    'implementations' => [
      impl_classifier(train_rows, test_rows),
      impl_reborn(train_rows, test_rows),
      impl_handrolled(train_rows, test_rows)
    ]
  }
end

FileUtils.mkdir_p([DATA_DIR, OUT_DIR])
dataset = G4::Datasets.sms(DATA_DIR, seed: SEED)
env = G4::Environment.capture(seed: SEED, classifier_source: 'checkout')
results = build_results(env, dataset, dataset[:train], dataset[:test])

stem = File.join(OUT_DIR, "#{results['run_date']}-naive-bayes-comparison")
File.write("#{stem}.json", JSON.pretty_generate(results))
File.write("#{stem}.md", markdown_report(results))

puts "Wrote #{stem}.json and #{stem}.md"
results['implementations'].each do |m|
  puts "#{m['name']}: accuracy=#{m['accuracy']}, spam_f1=#{m['spam_f1']}, loc=#{fmt(m.dig('loc', 'count'))}"
end
