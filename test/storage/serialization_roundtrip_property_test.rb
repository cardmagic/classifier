require_relative '../test_helper'
require_relative '../fixtures/default_tokenizer/corpus'
require 'rantly'
require 'tmpdir'

# Property tests for every Bayes serialization path. Each generated model uses
# the fixed categories Spam, Ham, and Updates and varies its tokenizer, training
# operations, and queries. The test runs under both Trustmark-enabled and
# consumer mode because it does not depend on Trustmark.
class SerializationRoundtripPropertyTest < Minitest::Test
  DEFAULT_CASES = 50
  CASES = [Integer(ENV.fetch('CONTRACT_PROPERTY_CASES', DEFAULT_CASES)), DEFAULT_CASES].max
  DEFAULT_SEED = 20_261_229
  BASE_SEED = Integer(ENV.fetch('CONTRACT_PROPERTY_SEED', DEFAULT_SEED))

  CATEGORIES = %i[Spam Ham Updates].freeze
  WORD_POOL = %w[
    alpha apple apply beta banana build gamma grape grow delta data drive
    spam buy cheap offer ham meeting project schedule sport goal team match
    café naïve résumé 東京 日本語 привет über
  ].freeze
  PUNCTUATION_TEXT = 'buy now!!! cheap-offer, alpha? (beta); "quoted" -- end... café/naïve; 東京 & привет'.freeze
  UNICODE_TEXT = 'café naïve résumé 東京 日本語 привет über'.freeze
  QUERY_POOL = [
    'alpha beta gamma', 'spam cheap offer', 'meeting project schedule',
    'café naïve 東京 привет', '', 'buy now!!! alpha?', 'completely unseen words',
    '日本語 résumé beta'
  ].freeze
  TOKENIZER_STYLES = %i[
    builtin default_porter default_porter2 default_short ngram_porter ngram_porter2_short
  ].freeze
  NON_DEFAULT_MIN_LENGTHS = [1, 2, 4, 5].freeze
  NGRAM_RANGES = [[1, 2], [1, 1], [2, 3], [2, 2]].freeze
  LEGACY_FIXTURE_DIR = File.expand_path('../fixtures/default_tokenizer/legacy-2.7.2', __dir__)

  def test_generated_models_survive_all_serialization_round_trips
    CASES.times do |index|
      run_property_case('bayes serialization round trips', index) do |context|
        input = {}
        context.call(input)
        model, queries, followup, untrained = build_generated_model(index, input)
        verify_all_round_trip_paths(model, queries, followup, untrained)
      end
    end
  end

  def test_legacy_bayes_fixtures_agree_and_survive_another_json_round_trip
    raw_json = File.read(File.join(LEGACY_FIXTURE_DIR, 'bayes.json'))
    json_data = JSON.parse(raw_json)

    assert_equal 1, json_data.fetch('version'), 'legacy JSON fixture version'

    json_model = Classifier::Bayes.from_json(raw_json)
    ruby_model = Marshal.load(File.binread(File.join(LEGACY_FIXTURE_DIR, 'bayes-ruby.marshal')))
    native_model = Marshal.load(File.binread(File.join(LEGACY_FIXTURE_DIR, 'bayes-native.marshal')))

    assert_models_agree(json_model, ruby_model, DefaultTokenizerFixtures::QUERIES, false, 'legacy ruby marshal')
    assert_models_agree(json_model, native_model, DefaultTokenizerFixtures::QUERIES, false, 'legacy native marshal')

    [json_model, ruby_model, native_model].each_with_index do |model, index|
      expected = expected_state(model, DefaultTokenizerFixtures::QUERIES, false)
      loaded = Classifier::Bayes.from_json(expected[:json])

      assert_loaded_model(model, loaded, expected, "legacy model #{index} json round trip")
    end
  end

  def test_from_json_rejects_truncated_malformed_and_wrong_type_json
    model = Classifier::Bayes.new(*CATEGORIES)
    model.train(:Spam, 'alpha beta gamma')
    valid_json = model.to_json
    invalid_inputs = {
      truncated: valid_json[0, valid_json.length / 2],
      malformed: '{"type":"bayes","categories":}',
      wrong_type: JSON.generate(JSON.parse(valid_json).merge('type' => 'lsi'))
    }

    invalid_inputs.each do |kind, input|
      assert_raises(StandardError, "#{kind} input must raise StandardError") do
        Classifier::Bayes.from_json(input)
      end
    end
  end

  private

  def verify_all_round_trip_paths(model, queries, followup, untrained)
    expected = expected_state(model, queries, untrained)
    json_loaded = verify_json_paths(model, expected)
    verify_marshal_path(model, expected)
    verify_storage_paths(model, expected)
    verify_followup_equivalence(model, json_loaded, queries, followup)
  end

  def expected_state(model, queries, untrained)
    baseline = model.as_json
    expected_json = model.to_json

    assert_equal baseline.to_json, expected_json, 'to_json must match the source as_json'
    assert_equal baseline, model.as_json, 'to_json must not change the source model'

    {
      as_json: baseline,
      data: JSON.parse(expected_json),
      json: expected_json,
      queries: queries,
      untrained: untrained
    }
  end

  def verify_json_paths(model, expected)
    json = model.to_json

    assert_equal expected[:json], json, 'to_json must be stable'
    assert_model_unchanged(model, expected[:as_json], expected[:data], 'to_json')

    from_string = Classifier::Bayes.from_json(json)

    assert_nil from_string.storage, 'from_json string must not attach storage'
    assert_loaded_model(model, from_string, expected, 'from_json string')

    from_hash = Classifier::Bayes.from_json(JSON.parse(json))

    assert_nil from_hash.storage, 'from_json hash must not attach storage'
    assert_loaded_model(model, from_hash, expected, 'from_json hash')
    from_string
  end

  def verify_marshal_path(model, expected)
    dumped = Marshal.dump(model)

    assert_model_unchanged(model, expected[:as_json], expected[:data], 'Marshal.dump')

    loaded = Marshal.load(dumped)

    assert_nil loaded.storage, 'Marshal load must not attach storage'
    assert_loaded_model(model, loaded, expected, 'marshal')
  end

  def verify_storage_paths(model, expected)
    verify_memory_storage_path(model, expected)
    Dir.mktmpdir('classifier-bayes-roundtrip') do |dir|
      verify_file_storage_path(model, dir, expected)
      verify_save_to_file_path(model, dir, expected)
    end
  end

  def verify_memory_storage_path(model, expected)
    storage = Classifier::Storage::Memory.new
    model.storage = storage
    model.save

    assert_equal expected[:json], storage.read, 'memory storage JSON after save'
    assert_model_unchanged(model, expected[:as_json], expected[:data], 'save memory')

    loaded = Classifier::Bayes.load(storage: storage)

    assert_equal storage, loaded.storage, 'Bayes.load memory must attach storage'
    assert_loaded_model(model, loaded, expected, 'storage memory')

    loaded.save

    assert_equal expected[:json], storage.read, 'memory JSON after resaving loaded model'

    loaded.train(:Updates, 'unsaved reload change alpha')

    refute_equal expected[:as_json], loaded.as_json, 'unsaved change must alter the loaded model'
    assert_predicate loaded, :dirty?, 'unsaved change must make the loaded model dirty'

    assert_same loaded, loaded.reload!, 'reload! must return the same instance'
    assert_equal storage, loaded.storage, 'reload! must preserve storage'
    assert_loaded_model(model, loaded, expected, 'reload!')

    updated = Classifier::Bayes.from_json(expected[:json])
    updated.train(:Ham, 'persisted reload change beta')
    updated.storage = storage
    updated.save

    assert_equal updated.to_json, storage.read, 'memory storage JSON after external save'

    assert_same loaded, loaded.reload, 'reload must return the same instance'
    assert_equal storage, loaded.storage, 'reload must preserve storage'
    assert_models_agree(updated, loaded, expected[:queries], false, 'reload')
    assert_model_unchanged(model, expected[:as_json], expected[:data], 'reload')
  end

  def verify_file_storage_path(model, dir, expected)
    path = File.join(dir, 'storage-bayes.json')
    storage = Classifier::Storage::File.new(path: path)
    model.storage = storage
    model.save

    assert_equal expected[:json], File.read(path), 'file storage JSON after save'
    assert_model_unchanged(model, expected[:as_json], expected[:data], 'save file storage')

    loaded = Classifier::Bayes.load(storage: storage)

    assert_equal storage, loaded.storage, 'Bayes.load file must attach storage'
    assert_loaded_model(model, loaded, expected, 'storage file')

    loaded.save

    assert_equal expected[:json], File.read(path), 'file JSON after resaving loaded model'
  end

  def verify_save_to_file_path(model, dir, expected)
    path = File.join(dir, 'save-to-file-bayes.json')
    model.save_to_file(path)

    assert_equal expected[:json], File.read(path), 'save_to_file JSON'
    assert_model_unchanged(model, expected[:as_json], expected[:data], 'save_to_file')

    loaded = Classifier::Bayes.load_from_file(path)

    assert_nil loaded.storage, 'load_from_file must not attach storage'
    assert_loaded_model(model, loaded, expected, 'save_to_file')
  end

  def verify_followup_equivalence(model, loaded, queries, followup)
    followup.each do |operation, category, text|
      apply_generated_operation(model, operation, category, text)
      apply_generated_operation(loaded, operation, category, text)
    end

    assert_equal model.as_json, loaded.as_json, 'follow-up operations must keep models equal'
    assert_tokenizer_parity(model, loaded, 'follow-up operations')
    assert_query_parity(model, loaded, queries, untrained_model?(model), 'follow-up operations')
  end

  def assert_loaded_model(original, loaded, expected, label)
    assert_instance_of Classifier::Bayes, loaded, "#{label}: loaded class"
    assert_equal expected[:as_json], loaded.as_json, "#{label}: as_json differs"
    assert_equal expected[:data], JSON.parse(loaded.to_json), "#{label}: JSON differs"
    assert_tokenizer_parity(original, loaded, label)
    assert_query_parity(original, loaded, expected[:queries], expected[:untrained], label)
    assert_model_unchanged(original, expected[:as_json], expected[:data], label)
  end

  def assert_models_agree(original, loaded, queries, untrained, label)
    assert_equal original.as_json, loaded.as_json, "#{label}: as_json differs"
    assert_equal JSON.parse(original.to_json), JSON.parse(loaded.to_json), "#{label}: JSON differs"
    assert_tokenizer_parity(original, loaded, label)
    assert_query_parity(original, loaded, queries, untrained, label)
  end

  def assert_model_unchanged(model, expected_as_json, expected_data, label)
    assert_equal expected_as_json, model.as_json, "#{label}: source as_json changed"
    assert_equal expected_data, JSON.parse(model.to_json), "#{label}: source JSON changed"
  end

  def assert_tokenizer_parity(original, loaded, label)
    if original.tokenizer
      assert_equal original.tokenizer.class, loaded.tokenizer.class, "#{label}: tokenizer class differs"
      assert_equal original.tokenizer.config, loaded.tokenizer.config, "#{label}: tokenizer config differs"
    else
      assert_nil loaded.tokenizer, "#{label}: tokenizer must stay nil"
    end
  end

  def assert_query_parity(original, loaded, queries, untrained, label)
    queries.each do |query|
      if untrained
        2.times do |pass|
          assert_untrained_error(original, query, "#{label}: original pass #{pass}")
          assert_untrained_error(loaded, query, "#{label}: loaded pass #{pass}")
        end
      else
        expected_scores = original.classifications(query)
        expected_label = original.classify(query)
        2.times do |pass|
          assert_equal expected_label, loaded.classify(query), "#{label}: classify pass #{pass} query=#{query.inspect}"
          assert_equal expected_scores, loaded.classifications(query),
                       "#{label}: classifications pass #{pass} query=#{query.inspect}"
        end
        assert_equal expected_label, original.classify(query), "#{label}: original repeated classify changed"
        assert_equal expected_scores, original.classifications(query),
                     "#{label}: original repeated classifications changed"
      end
    end
  end

  def assert_untrained_error(model, query, label)
    assert_raises(Classifier::NotFittedError, "#{label}: classify") { model.classify(query) }
    assert_raises(Classifier::NotFittedError, "#{label}: classifications") { model.classifications(query) }
  end

  def untrained_model?(model)
    model.classifications('serialization probe')
    false
  rescue Classifier::NotFittedError
    true
  end

  def build_generated_model(index, input)
    style = TOKENIZER_STYLES[index % TOKENIZER_STYLES.size]
    input[:tokenizer_style] = style
    block = index / TOKENIZER_STYLES.size
    min_word_length = block.even? ? Classifier.config.min_word_length : nondefault_min_word_length(index)
    tokenizer = build_tokenizer(style, index)
    input[:tokenizer] = tokenizer ? { class: tokenizer.class.name, config: tokenizer.config } : nil
    input[:min_word_length] = min_word_length
    operations = generate_operations(index)
    input[:operations] = operations
    queries = build_queries(index, operations)
    input[:queries] = queries
    followup = build_followup_operations(index, operations)
    input[:followup_operations] = followup

    model = Classifier::Bayes.new(*CATEGORIES, min_word_length: min_word_length, tokenizer: tokenizer)
    operations.each { |operation, category, text| apply_generated_operation(model, operation, category, text) }
    [model, queries, followup, operations.empty?]
  end

  def build_tokenizer(style, index)
    default_length = Classifier.config.min_word_length
    case style
    when :builtin
      nil
    when :default_porter
      Classifier::Tokenizer::Default.new(min_word_length: default_length)
    when :default_porter2
      Classifier::Tokenizer::Default.new(min_word_length: nondefault_min_word_length(index), stemmer: :porter2)
    when :default_short
      Classifier::Tokenizer::Default.new(min_word_length: nondefault_min_word_length(index), stemmer: :porter)
    when :ngram_porter
      Classifier::Tokenizer::NGram.new(
        range: NGRAM_RANGES[(index / TOKENIZER_STYLES.size) % NGRAM_RANGES.size],
        base: Classifier::Tokenizer::Default.new(min_word_length: default_length)
      )
    when :ngram_porter2_short
      Classifier::Tokenizer::NGram.new(
        range: NGRAM_RANGES[(index / TOKENIZER_STYLES.size) % NGRAM_RANGES.size],
        base: Classifier::Tokenizer::Default.new(min_word_length: nondefault_min_word_length(index),
                                                 stemmer: :porter2)
      )
    end
  end

  def nondefault_min_word_length(index)
    NON_DEFAULT_MIN_LENGTHS[(index / 2) % NON_DEFAULT_MIN_LENGTHS.size]
  end

  def generate_operations(index)
    return [] if (index % 10).zero?

    empty_category = (index % 4).zero? ? CATEGORIES[index % CATEGORIES.size] : nil
    targets = empty_category ? CATEGORIES - [empty_category] : CATEGORIES.dup
    operations = []

    base_category = targets[index % targets.size]
    operations << [:train, base_category, random_text(min_tokens: 2)]

    punctuation_category = targets[(index + 1) % targets.size]
    operations << [:train, punctuation_category, PUNCTUATION_TEXT]

    unicode_category = targets[(index + 2) % targets.size]
    operations << [:train, unicode_category, UNICODE_TEXT]

    operations << [:train, targets[(index + 1) % targets.size], ''] if (index % 4) == 2

    if (index % 4) == 3
      category = targets[(index + 2) % targets.size]
      text = random_text(min_tokens: 1)
      operations << [:train, category, text]
      operations << [:train, category, text]
    end

    if (index % 5) == 3
      category = targets[(index + 1) % targets.size]
      text = random_text(min_tokens: 1)
      operations << [:train, category, text]
      operations << [:untrain, category, text]
    end

    Rantly { range(0, 2) }.times do
      operations << [:train, Rantly { choose(*targets) }, random_text]
    end

    operations
  end

  def build_queries(index, operations)
    queries = Array.new(4) { |offset| QUERY_POOL[(index + offset) % QUERY_POOL.size] }
    trained_text = operations.find { |operation, _category, text| operation == :train && !text.empty? }&.last
    queries << trained_text if trained_text
    queries
  end

  def build_followup_operations(index, operations)
    category = CATEGORIES[(index + 1) % CATEGORIES.size]
    text = "further training delta echo #{index}"
    followup = [[:train, category, text]]
    removed_document = operations.find { |operation, _category, body| operation == :train && !body.empty? }
    followup << [:untrain, removed_document[1], removed_document[2]] if removed_document
    followup << [:untrain, category, text]
    followup
  end

  def apply_generated_operation(model, operation, category, text)
    case operation
    when :train
      model.train(category, text)
    when :untrain
      model.untrain(category, text)
    else
      raise ArgumentError, "unknown generated operation: #{operation.inspect}"
    end
  end

  def random_text(min_tokens: 0)
    Rantly do
      count = range(min_tokens, min_tokens + 4)
      Array.new(count) { WORD_POOL[range(0, WORD_POOL.size - 1)] }.join(' ')
    end
  end

  def run_property_case(property, index)
    seed = BASE_SEED + index
    Kernel.srand(seed)
    context = nil
    yield ->(value) { context = value }
  rescue Minitest::Assertion, StandardError => e
    details = "#{property} failed: seed=#{seed} case=#{index} input=#{context.inspect}"
    warn details
    raise Minitest::Assertion, "#{details}: #{e.class}: #{e.message}"
  end
end
