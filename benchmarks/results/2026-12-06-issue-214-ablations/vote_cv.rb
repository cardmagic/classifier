# Compares LSI vote rules by cross-validation on the training split only.
# The test split is never part of a fold.
#
#   ruby vote_cv.rb ROOT sms|20ng [FOLDS] [MAX_FOLDS]
#
# ROOT is a classifier checkout with the native extension compiled.
root, dataset = ARGV.first(2)
folds = (ARGV[2] || 5).to_i
max_folds = (ARGV[3] || 99).to_i
$LOAD_PATH.unshift(File.join(root, 'lib'))
require 'classifier'
require 'json'
require 'open3'
require 'fileutils'
%w[datasets split metrics].each { |file| require File.join(root, 'benchmarks/lib/g4', file) }

NEIGHBOR_COUNTS = [1, 3, 5, 10, 25, 50].freeze

def window_sum(prox, size)
  prox.first(size).each_with_object(Hash.new(0.0)) { |(category, score), votes| votes[category] += score }
end

def window_count(prox, size)
  prox.first(size).each_with_object(Hash.new(0.0)) { |(category, _), votes| votes[category] += 1 }
end

def vote_rules
  rules = {}
  %w[raw cos].each do |sim|
    rules["#{sim}/sum@0.30(legacy)"] = ->(prox, _counts, n) { window_sum(prox, (n * 0.30).round) }
    [0.30, 1.0].each do |cut|
      rules["#{sim}/classnorm@#{cut}"] = lambda do |prox, counts, n|
        window_sum(prox, (n * cut).round).to_h { |category, score| [category, score / counts[category]] }
      end
    end
    NEIGHBOR_COUNTS.each do |k|
      rules["#{sim}/top#{k}"] = ->(prox, _counts, _n) { window_sum(prox, k) }
      rules["#{sim}/top#{k}-count"] = ->(prox, _counts, _n) { window_count(prox, k) }
    end
  end
  rules
end

def build_index(train)
  lsi = Classifier::LSI.new(auto_rebuild: false)
  train.each_with_index { |(label, text), i| lsi.add_item("t#{i}", label) { text } }
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  lsi.build_index
  warn "built #{train.size} in #{(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)}s"
  lsi
end

def neighbors(lsi, text, category)
  { 'raw' => lsi.proximity_array_for_content(text).map { |item, score| [category[item], score] },
    'cos' => lsi.proximity_norms_for_content(text).map { |item, score| [category[item], score] } }
end

def fold_predictions(train, validation, rules)
  lsi = build_index(train)
  category = train.each_with_index.to_h { |(label, _), i| ["t#{i}", label] }
  counts = train.map(&:first).tally
  predictions = Hash.new { |hash, key| hash[key] = [] }
  validation.each do |(_, text)|
    prox = neighbors(lsi, text, category)
    rules.each do |name, rule|
      votes = rule.call(prox.fetch(name.split('/').first), counts, train.size)
      predictions[name] << votes.max_by { |_, score| score }&.first
    end
  end
  predictions
end

data_dir = File.join(root, 'benchmarks/data')
data = dataset == 'sms' ? G4::Datasets.sms(data_dir, seed: 42) : G4::Datasets.newsgroups(data_dir)
train = data[:train]
labels = train.map(&:first).uniq.sort
rules = vote_rules
results = Hash.new { |hash, key| hash[key] = [] }
G4::Split.stratified_folds(train, folds: folds, seed: 42).first(max_folds).each do |fold_train, validation|
  predictions = fold_predictions(fold_train, validation, rules)
  gold = validation.map(&:first)
  rules.each_key { |name| results[name] << G4::Metrics.score(gold, predictions[name], labels) }
end

positive = dataset == 'sms' ? 'spam' : nil
mean = ->(runs, metric) { runs.sum(&metric) / runs.size }
rows = results.map do |name, runs|
  [name, mean.call(runs, ->(r) { r[:accuracy] }), mean.call(runs, ->(r) { r[:macro_f1] }),
   positive ? mean.call(runs, ->(r) { r[:per_class][positive][:f1] }) : nil, runs.sum { |r| r[:unclassified] }]
end
puts "variant | acc | macroF1 | #{positive}F1 | unclassified (#{results.values.first.size} folds, train split only)"
rows.sort_by { |row| -row[2] }.each { |row| puts row.map { |x| x.is_a?(Float) ? x.round(4) : x }.join(' | ') }
