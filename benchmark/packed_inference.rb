# Run with a local checkout of cardmagic/classifier-models:
#   ruby -Ilib benchmark/packed_inference.rb /path/to/classifier-models/models
require 'classifier'
require 'json'
require 'objspace'

MODELS = %w[sms-spam-filter imdb-sentiment toxic-comments ag-news bbc-news emotion-detection language-detection].freeze

def seconds(variant, queries)
  GC.start
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  queries.each { |query| variant.call(query) }
  Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
end

def median_seconds(variants, queries)
  variants.each_value { |variant| queries.first(120).each { |query| variant.call(query) } }
  times = Hash.new { |hash, key| hash[key] = [] }
  5.times do |iteration|
    variants.keys.rotate(iteration).each do |name|
      times[name] << seconds(variants[name], queries)
    end
  end
  times.transform_values { |samples| samples.sort[2] }
end

def verify(variants, queries)
  queries.each do |query|
    expected = variants[:baseline].call(query)
    result = variants[:packed].call(query)
    raise 'score or category order mismatch' unless expected.to_a == result.to_a
    raise 'label mismatch' unless Classifier::Bayes.best_label(expected) == Classifier::Bayes.best_label(result)
  end
  median_seconds(variants, queries)
end

def packed_bytes(packed)
  arena = packed.instance_variable_get(:@rows)
  native = arena.instance_variable_get(:@native)
  ObjectSpace.memsize_of(packed.instance_variable_get(:@word_rows)) +
    ObjectSpace.memsize_of(arena) + (native ? ObjectSpace.memsize_of(native) : 0)
end

def table_bytes(model, packed)
  # Retained scoring tables only, not process RSS, compilation transients or
  # shared symbols. Native TypedData reports its arena storage to ObjectSpace.
  counts = model.instance_variable_get(:@categories)
  automatic = model.instance_variable_get(:@packed_cache).scorer
  { baseline: ObjectSpace.memsize_of(counts) + counts.values.sum { |row| ObjectSpace.memsize_of(row) },
    packed_snapshot: packed_bytes(packed), automatic_cache: packed_bytes(automatic),
    automatic_cached_terms: automatic.instance_variable_get(:@word_rows).size }
end

directory = ARGV.fetch(0) { abort "usage: ruby -Ilib #{__FILE__} /path/to/classifier-models/models" }
MODELS.each do |name|
  model = Classifier::Bayes.from_json(File.read(File.join(directory, "#{name}.json")))
  packed = model.packed_inference
  begin
    state = model.send(:batch_snapshot)
    vocabularies = state[:categories].values.map(&:keys)
    random = Random.new(4242)
    words = Array.new(2000) do |i|
      (vocabularies[i % vocabularies.size].sample(15, random: random) + [:__completely_unseen_token_123__]).uniq
    end
    words.concat([[], [:__completely_unseen_token_123__]])
    texts = words.first(600).map { |terms| terms.join(' ') }
    texts.concat(['', 'I love this movie and the characters', 'Win a prize now, claim your free offer',
                  'A quiet meeting tomorrow', 'completelyunknownwordxyz', 'repeated repeated repeated'])
    baseline = lambda do |terms|
      Classifier::Bayes.score_words(terms, state[:categories], state[:category_word_count],
                                   state[:category_counts], state[:vocab_size], state[:training_count])
    end
    scorer = verify({ baseline: baseline, packed: ->(terms) { packed.send(:score_terms, terms) } }, words)
    end_to_end = verify({ baseline: ->(text) { baseline.call(model.send(:tokenize, text).keys) },
                         packed: ->(text) { model.classifications(text) } }, texts)
    raise "default native scoring not active for #{name}" unless model.instance_variable_get(:@packed_cache).scorer.is_a?(Classifier::Bayes::PackedInference)

    puts JSON.generate(model: name, exact_score_cases: words.size + texts.size, table_bytes: table_bytes(model, packed),
                       scorer_seconds: scorer, end_to_end_seconds: end_to_end)
  ensure
    packed.close
  end
end
