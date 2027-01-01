require_relative '../test_helper'
require 'stringio'

# Splits on "|" and keeps terms as given: no stemming, case, or stop words.
class PipeTestTokenizer
  include Classifier::Tokenizer

  attr_reader :calls

  def initialize(separator: '|')
    @separator = separator
    @calls = 0
  end

  def tokenize(text)
    @calls += 1
    text.split(@separator)
  end

  def config = { 'separator' => @separator }
end

# Has tokenize but does not include Classifier::Tokenizer.
class PlainTestTokenizer
  def tokenize(text) = text.split('|')
end

# Includes the module but its config cannot be stored as JSON.
class BadConfigTestTokenizer
  include Classifier::Tokenizer

  def tokenize(text) = text.split('|')
  def config = { 'pattern' => /\|/ }
end

# Its config contains itself.
class CircularConfigTestTokenizer
  include Classifier::Tokenizer

  def tokenize(text) = text.split('|')

  def config
    config = { 'separator' => '|' }
    config['self'] = config
    config
  end
end

# Its config repeats one array without containing itself.
class SharedConfigTestTokenizer
  include Classifier::Tokenizer

  def initialize(left: nil, right: nil); end
  def tokenize(text) = text.split('|')

  def config
    shared = %w[a b]
    { 'left' => shared, 'right' => shared }
  end
end

# Holds a Proc, so Marshal cannot dump it.
class UnmarshalableTestTokenizer
  include Classifier::Tokenizer

  def initialize
    @splitter = ->(text) { text.split('|') }
  end

  def tokenize(text) = @splitter.call(text)
end

class TokenizerTest < Minitest::Test
  A_TEXTS = %w[Alpha|Beta|Gamma Alpha|Delta|Beta Gamma|Alpha|Epsilon].freeze
  B_TEXTS = %w[Zeta|Eta|Theta Eta|Iota|Zeta Theta|Kappa|Eta].freeze
  QUERIES = %w[Alpha|Beta Eta|Theta Alpha|Eta|Omega].freeze

  NGRAM_A = ['New York is a big city', 'The New York subway runs all night', 'Visit New York in the fall'].freeze
  NGRAM_B = ['York is a small city in England', 'The old town of York has walls', 'Trains run from York to London'].freeze
  NGRAM_QUERIES = ['new york city', 'york england walls', 'night subway'].freeze

  # name => [builder, scorer]
  CLASSES = {
    bayes: [
      lambda do |tokenizer, a, b|
        Classifier::Bayes.new(:a, :b, tokenizer: tokenizer).tap { |m| m.train(a: a, b: b) }
      end,
      ->(model, query) { model.classifications(query) }
    ],
    logistic_regression: [
      lambda do |tokenizer, a, b|
        model = Classifier::LogisticRegression.new(:a, :b, tokenizer: tokenizer)
        model.train(a: a, b: b)
        Kernel.srand(7)
        model.fit
      end,
      ->(model, query) { model.probabilities(query) }
    ],
    lsi: [
      lambda do |tokenizer, a, b|
        Classifier::LSI.new(tokenizer: tokenizer).tap do |m|
          a.each { |t| m.add_item(t, :a) }
          b.each { |t| m.add_item(t, :b) }
        end
      end,
      # Categories come back as Strings after JSON loading, as they always have.
      ->(model, query) { [model.classify(query)&.to_s, model.vote(query).transform_keys(&:to_s), model.search(query, 3)] }
    ],
    knn: [
      ->(tokenizer, a, b) { Classifier::KNN.new(k: 3, tokenizer: tokenizer).tap { |m| m.add(a: a, b: b) } },
      lambda do |model, query|
        result = model.classify_with_neighbors(query)
        [result[:category]&.to_s, result[:confidence], result[:votes].transform_keys(&:to_s),
         result[:neighbors].map { |n| [n[:item], n[:category].to_s, n[:similarity]] }]
      end
    ],
    tfidf: [
      ->(tokenizer, a, b) { Classifier::TFIDF.new(tokenizer: tokenizer).tap { |m| m.fit(a + b) } },
      ->(model, query) { model.transform(query) }
    ]
  }.freeze

  KLASSES = { bayes: Classifier::Bayes, logistic_regression: Classifier::LogisticRegression, lsi: Classifier::LSI,
              knn: Classifier::KNN, tfidf: Classifier::TFIDF }.freeze

  def setup
    @tmpdir = Dir.mktmpdir
  end

  def teardown
    FileUtils.remove_entry(@tmpdir) if @tmpdir && File.exist?(@tmpdir)
  end

  def build(name, tokenizer)
    if tokenizer.is_a?(Classifier::Tokenizer::NGram)
      CLASSES[name][0].call(tokenizer, NGRAM_A, NGRAM_B)
    else
      CLASSES[name][0].call(tokenizer, A_TEXTS, B_TEXTS)
    end
  end

  def scores(name, model, queries = QUERIES + NGRAM_QUERIES)
    queries.map { |query| CLASSES[name][1].call(model, query) }
  end

  def custom_tokenizers
    { pipe: PipeTestTokenizer.new, ngram: Classifier::Tokenizer::NGram.new(range: [1, 2]) }
  end

  def terms_of(name, model)
    case name
    when :bayes then model.instance_variable_get(:@categories).values.flat_map(&:keys)
    when :logistic_regression then model.weights(:a).keys
    when :lsi then model.instance_variable_get(:@items).values.flat_map { |node| node.word_hash.keys }
    when :knn then terms_of(:lsi, model.instance_variable_get(:@lsi))
    when :tfidf then model.vocabulary.keys
    end
  end

  # --- Interface ---------------------------------------------------------

  def test_objects_without_tokenize_raise
    [lambda(&:split), Object.new, 'split'].each do |bad|
      KLASSES.each do |name, klass|
        error = assert_raises(ArgumentError, name.to_s) do
          name == :lsi ? klass.new(tokenizer: bad) : CLASSES[name][0].call(bad, A_TEXTS, B_TEXTS)
        end
        assert_match(/tokenize/, error.message)
        assert_match(/Classifier::Tokenizer/, error.message)
      end
    end
  end

  def test_each_class_trains_and_scores_on_custom_terms
    KLASSES.each_key do |name|
      tokenizer = PipeTestTokenizer.new
      model = build(name, tokenizer)
      trained_calls = tokenizer.calls

      assert_includes terms_of(name, model), :Alpha, name
      assert_includes terms_of(name, model), :Eta, name
      refute_includes terms_of(name, model), :alpha, name

      scores(name, model, ['Alpha|Beta'])

      assert_operator tokenizer.calls, :>, trained_calls, "#{name} query did not use the tokenizer"
    end
  end

  def test_each_class_classifies_with_custom_terms
    assert_equal 'A', build(:bayes, PipeTestTokenizer.new).classify('Alpha|Beta')
    assert_equal 'B', build(:bayes, PipeTestTokenizer.new).classify('Eta|Theta')
    assert_equal 'A', build(:logistic_regression, PipeTestTokenizer.new).classify('Alpha|Beta')
    assert_equal :a, build(:lsi, PipeTestTokenizer.new).classify('Alpha|Beta')
    assert_equal 'b', build(:knn, PipeTestTokenizer.new).classify('Eta|Theta')
    assert_equal %i[Alpha Beta], build(:tfidf, PipeTestTokenizer.new).transform('Alpha|Beta').keys
  end

  def test_tokenizer_reader
    tokenizer = PipeTestTokenizer.new

    KLASSES.each_key { |name| assert_same tokenizer, build(name, tokenizer).tokenizer, name }
    assert_nil Classifier::Bayes.new(:a, :b).tokenizer
    assert_nil Classifier::KNN.new.tokenizer
  end

  def test_bayes_untrain_uses_the_tokenizer
    model = Classifier::Bayes.new(:a, :b, tokenizer: PipeTestTokenizer.new)
    model.train(a: 'Alpha|Beta')
    model.untrain(a: 'Alpha|Beta')

    assert_empty model.instance_variable_get(:@categories)[:A]
  end

  def test_streaming_and_batch_training_use_the_tokenizer
    stream = -> { StringIO.new("Alpha|Beta\nGamma|Delta\n") }
    bayes = Classifier::Bayes.new(:a, :b, tokenizer: PipeTestTokenizer.new)
    bayes.train_from_stream(:a, stream.call)
    bayes.train_batch(:b, %w[Eta|Zeta])
    lr = Classifier::LogisticRegression.new(:a, :b, tokenizer: PipeTestTokenizer.new)
    lr.train_from_stream(:a, stream.call)
    lr.train_batch(:b, %w[Eta|Zeta])
    lsi = Classifier::LSI.new(tokenizer: PipeTestTokenizer.new)
    lsi.train_from_stream(:a, stream.call)
    lsi.add_batch(b: %w[Eta|Zeta])
    knn = Classifier::KNN.new(tokenizer: PipeTestTokenizer.new)
    knn.train_from_stream(:a, stream.call)
    knn.train_batch(:b, %w[Eta|Zeta])
    tfidf = Classifier::TFIDF.new(tokenizer: PipeTestTokenizer.new)
    tfidf.fit_from_stream(stream.call)

    { bayes: bayes, logistic_regression: lr.fit, lsi: lsi, knn: knn }.each do |name, model|
      assert_includes terms_of(name, model), :Alpha, name
      assert_includes terms_of(name, model), :Eta, name
    end
    assert_equal %i[Alpha Beta Gamma Delta], tfidf.vocabulary.keys
  end

  def test_min_word_length_is_ignored_with_a_tokenizer_but_saved
    model = Classifier::Bayes.new(:a, :b, min_word_length: 10, tokenizer: PipeTestTokenizer.new)
    model.train(a: 'ab|cd')

    assert_equal %i[ab cd], model.instance_variable_get(:@categories)[:A].keys
    assert_equal 10, JSON.parse(model.to_json)['min_word_length']
  end

  def test_tfidf_rejects_tokenizer_with_ngram_range
    error = assert_raises(ArgumentError) do
      Classifier::TFIDF.new(ngram_range: [1, 2], tokenizer: PipeTestTokenizer.new)
    end
    assert_match(/Tokenizer::NGram/, error.message)
    assert_instance_of PipeTestTokenizer, Classifier::TFIDF.new(ngram_range: [1, 1], tokenizer: PipeTestTokenizer.new).tokenizer
  end

  # --- Save and load -----------------------------------------------------

  def test_to_json_round_trip
    KLASSES.each do |name, klass|
      custom_tokenizers.each do |kind, tokenizer|
        model = build(name, tokenizer)
        loaded = klass.from_json(model.to_json)

        assert_instance_of tokenizer.class, loaded.tokenizer, "#{name} #{kind}"
        assert_equal scores(name, model), scores(name, loaded), "#{name} #{kind}"
      end
    end
  end

  def test_json_names_class_and_config
    data = JSON.parse(build(:bayes, PipeTestTokenizer.new(separator: '|')).to_json)

    assert_equal({ 'class' => 'PipeTestTokenizer', 'config' => { 'separator' => '|' } }, data['tokenizer'])
  end

  def test_save_and_load_with_file_and_memory_storage
    KLASSES.each do |name, klass|
      custom_tokenizers.each do |kind, tokenizer|
        model = build(name, tokenizer)
        expected = scores(name, model)

        memory = Classifier::Storage::Memory.new
        model.storage = memory
        model.save

        assert_equal expected, scores(name, klass.load(storage: memory)), "#{name} #{kind} memory"

        file = Classifier::Storage::File.new(path: File.join(@tmpdir, "#{name}-#{kind}.json"))
        model.storage = file
        model.save

        assert_equal expected, scores(name, klass.load(storage: file)), "#{name} #{kind} file"

        path = File.join(@tmpdir, "#{name}-#{kind}-legacy.json")
        model.save_to_file(path)

        assert_equal expected, scores(name, klass.load_from_file(path)), "#{name} #{kind} save_to_file"
      end
    end
  end

  def test_reload
    KLASSES.each_key do |name|
      custom_tokenizers.each do |kind, tokenizer|
        model = build(name, tokenizer)
        expected = scores(name, model)
        model.storage = Classifier::Storage::Memory.new
        model.save
        model.reload

        assert_instance_of tokenizer.class, model.tokenizer, "#{name} #{kind}"
        assert_equal expected, scores(name, model), "#{name} #{kind}"
      end
    end
  end

  def test_checkpoint_load
    KLASSES.each do |name, klass|
      custom_tokenizers.each do |kind, tokenizer|
        model = build(name, tokenizer)
        expected = scores(name, model)
        storage = Classifier::Storage::File.new(path: File.join(@tmpdir, "#{name}-#{kind}.json"))
        model.storage = storage
        model.save_checkpoint('one')
        loaded = klass.load_checkpoint(storage: storage, checkpoint_id: 'one')

        assert_equal expected, scores(name, loaded), "#{name} #{kind}"
      end
    end
  end

  def test_marshal_round_trip
    KLASSES.each_key do |name|
      custom_tokenizers.each do |kind, tokenizer|
        model = build(name, tokenizer)
        loaded = Marshal.load(Marshal.dump(model))

        assert_instance_of tokenizer.class, loaded.tokenizer, "#{name} #{kind}"
        assert_equal scores(name, model), scores(name, loaded), "#{name} #{kind}"
      end
    end
  end

  def test_marshal_of_unmarshalable_tokenizer_raises_type_error
    model = build(:bayes, UnmarshalableTestTokenizer.new)

    assert_raises(TypeError) { Marshal.dump(model) }
  end

  def test_unsavable_tokenizers_raise_and_write_nothing
    [PlainTestTokenizer.new, BadConfigTestTokenizer.new].each do |tokenizer|
      KLASSES.each_key do |name|
        model = build(name, tokenizer)
        model.train(a: 'Alpha|Omega') if name == :logistic_regression # fit clears dirty

        assert_predicate model, :dirty?, name.to_s
        assert_raises(Classifier::TokenizerError, name.to_s) { model.to_json }

        memory = Classifier::Storage::Memory.new
        model.storage = memory
        assert_raises(Classifier::TokenizerError, name.to_s) { model.save }
        assert_nil memory.read, name.to_s
        assert_predicate model, :dirty?, name.to_s

        path = File.join(@tmpdir, "#{name}.json")
        File.write(path, 'existing')
        assert_raises(Classifier::TokenizerError, name.to_s) { model.save_to_file(path) }
        assert_equal 'existing', File.read(path), name.to_s

        file = Classifier::Storage::File.new(path: path)
        model.storage = file
        assert_raises(Classifier::TokenizerError, name.to_s) { model.save }
        assert_equal 'existing', File.read(path), name.to_s
        assert_predicate model, :dirty?, name.to_s
      end
    end
  end

  def test_error_names_the_tokenizer
    error = assert_raises(Classifier::TokenizerError) { build(:bayes, PlainTestTokenizer.new).to_json }

    assert_match(/PlainTestTokenizer/, error.message)
    assert_match(/Classifier::Tokenizer/, error.message)
  end

  def tokenizer_path(name, data)
    name == :knn ? data['lsi'] : data
  end

  def test_loading_unknown_or_unsafe_tokenizer_class_raises
    {
      'NoSuchTokenizer' => /require it before loading/,
      'Missing::Nested::Tokenizer' => /require it before loading/,
      'PlainTestTokenizer' => /does not include Classifier::Tokenizer/,
      'File' => /does not include Classifier::Tokenizer/,
      'Kernel' => /does not include Classifier::Tokenizer/,
      'system("x")' => /invalid class name/
    }.each do |class_name, message|
      KLASSES.each do |name, klass|
        data = JSON.parse(build(name, PipeTestTokenizer.new).to_json)
        tokenizer_path(name, data)['tokenizer']['class'] = class_name

        error = assert_raises(Classifier::TokenizerError, "#{name} #{class_name}") { klass.from_json(JSON.generate(data)) }
        assert_match message, error.message
      end
    end
  end

  def test_reload_with_unknown_tokenizer_leaves_model_unchanged
    model = build(:bayes, PipeTestTokenizer.new)
    expected = scores(:bayes, model)
    data = JSON.parse(model.to_json)
    data['tokenizer']['class'] = 'NoSuchTokenizer'
    model.storage = Classifier::Storage::Memory.new
    model.storage.write(JSON.generate(data))

    assert_raises(Classifier::TokenizerError) { model.reload! }
    assert_equal expected, scores(:bayes, model)
  end

  def test_json_without_tokenizer_loads_default
    KLASSES.each do |name, klass|
      data = JSON.parse(build(name, PipeTestTokenizer.new).to_json)
      tokenizer_path(name, data).delete('tokenizer')

      assert_nil klass.from_json(JSON.generate(data)).tokenizer, name
    end
  end

  # --- Built-in tokenizers -----------------------------------------------

  def test_default_settings
    tokenizer = Classifier::Tokenizer::Default.new

    assert_predicate tokenizer, :frozen?
    assert_equal({ 'min_word_length' => 3, 'symbols' => false, 'stopwords' => true }, tokenizer.config)
    assert_equal %w[the new york time report], Classifier::Tokenizer::Default.new(stopwords: false).tokenize('The New York Times reported')
    assert_equal %w[york time report], tokenizer.tokenize('The New York Times reported')
    assert_equal %w[free !!!], Classifier::Tokenizer::Default.new(symbols: true).tokenize('Free!!!')
    assert_raises(ArgumentError) { Classifier::Tokenizer::Default.new(min_word_length: '3') }
  end

  def test_default_stemmer_option
    porter2 = Classifier::Tokenizer::Default.new(stemmer: :porter2)

    assert_equal :porter, Classifier::Tokenizer::Default.new.stemmer
    assert_equal :porter2, porter2.stemmer
    assert_equal :porter2, Classifier::Tokenizer::Default.new(stemmer: 'porter2').stemmer
    assert_equal %w[gener fairli], Classifier::Tokenizer::Default.new.tokenize('Generously, fairly')
    assert_equal %w[generous fair], porter2.tokenize('Generously, fairly')
    assert_equal({ 'min_word_length' => 3, 'symbols' => false, 'stopwords' => true, 'stemmer' => 'porter2' },
                 porter2.config)
    error = assert_raises(ArgumentError) { Classifier::Tokenizer::Default.new(stemmer: :snowball) }
    assert_match(/stemmer must be one of \[:porter, :porter2\]/, error.message)
  end

  def test_porter2_tokenizer_round_trips
    tokenizer = Classifier::Tokenizer::Default.new(stemmer: :porter2, stopwords: false)
    from_json = Classifier::Tokenizer.load(JSON.parse(JSON.generate(Classifier::Tokenizer.dump(tokenizer))))
    from_marshal = Marshal.load(Marshal.dump(tokenizer))

    [from_json, from_marshal].each do |copy|
      assert_equal tokenizer.config, copy.config
      assert_equal tokenizer.tokenize('The generously fair games'), copy.tokenize('The generously fair games')
    end
  end

  def test_model_with_porter2_tokenizer_saves_and_loads
    tokenizer = Classifier::Tokenizer::Default.new(stemmer: :porter2)
    model = Classifier::Bayes.new(:kind, :mean, tokenizer: tokenizer)
    model.train(kind: ['Generously helping people', 'A generous gift'], mean: ['Cruelly mocking people', 'A cruel joke'])
    loaded = Classifier::Bayes.from_json(model.to_json)

    assert_equal :porter2, loaded.tokenizer.stemmer
    assert_equal model.classifications('generously'), loaded.classifications('generously')
    assert_equal 'Kind', loaded.classify('generously')
  end

  def test_ngram_terms
    tokenizer = Classifier::Tokenizer::NGram.new(range: [1, 2], base: Classifier::Tokenizer::Default.new(stopwords: false))

    assert_equal %w[new york time new_york york_time], tokenizer.tokenize('New York Times')
    assert_equal %w[york_time time_big], Classifier::Tokenizer::NGram.new(range: [2, 2]).tokenize('new york times big')
    assert_equal %w[york_time_big], Classifier::Tokenizer::NGram.new(range: [3, 3]).tokenize('New York Times big')
    assert_predicate tokenizer, :frozen?
    assert_predicate tokenizer.range, :frozen?
  end

  def test_circular_config_raises_tokenizer_error
    error = assert_raises(Classifier::TokenizerError) { Classifier::Tokenizer.dump(CircularConfigTestTokenizer.new) }
    assert_match(/CircularConfigTestTokenizer/, error.message)

    model = Classifier::Bayes.new(:a, :b, tokenizer: CircularConfigTestTokenizer.new)
    assert_raises(Classifier::TokenizerError) { model.to_json }
  end

  def test_config_may_repeat_a_value_that_is_not_circular
    assert_equal({ 'class' => 'SharedConfigTestTokenizer', 'config' => { 'left' => %w[a b], 'right' => %w[a b] } },
                 Classifier::Tokenizer.dump(SharedConfigTestTokenizer.new))
  end

  def test_ngram_rejects_a_nil_base
    error = assert_raises(ArgumentError) { Classifier::Tokenizer::NGram.new(base: nil) }
    assert_match(/base/, error.message)
  end

  def test_ngram_rejects_bad_ranges
    [[0, 2], [2, 1], [1], [1, 2, 3], %w[1 2], 2].each do |range|
      assert_raises(ArgumentError, range.inspect) { Classifier::Tokenizer::NGram.new(range: range) }
    end
    assert_raises(ArgumentError) { Classifier::Tokenizer::NGram.new(base: lambda(&:split)) }
  end

  def test_ngram_config_round_trip
    tokenizer = Classifier::Tokenizer::NGram.new(range: [1, 3], base: PipeTestTokenizer.new(separator: ','))
    rebuilt = Classifier::Tokenizer.load(Classifier::Tokenizer.dump(tokenizer))

    assert_equal [1, 3], rebuilt.range
    assert_equal tokenizer.tokenize('a,b,c'), rebuilt.tokenize('a,b,c')
  end

  def test_ngram_over_unsavable_base_cannot_be_saved
    tokenizer = Classifier::Tokenizer::NGram.new(base: PlainTestTokenizer.new)

    assert_raises(Classifier::TokenizerError) { Classifier::Tokenizer.dump(tokenizer) }
  end

  def test_tokenize_is_required
    tokenizer = Class.new { include Classifier::Tokenizer }.new

    assert_raises(NotImplementedError) { tokenizer.tokenize('text') }
    assert_equal({}, tokenizer.config)
  end

  def test_anonymous_tokenizer_cannot_be_saved
    tokenizer = Class.new do
      include Classifier::Tokenizer

      def tokenize(text) = text.split
    end.new

    assert_raises(Classifier::TokenizerError) { Classifier::Tokenizer.dump(tokenizer) }
  end

  def test_term_counts_drop_empty_terms_and_keep_order
    tokenizer = PipeTestTokenizer.new

    assert_equal({ b: 2, a: 1 }, Classifier::Tokenizer.term_counts(tokenizer, 'b||a|b|'))
  end
end

require_relative 'tokenizer_property_test'
