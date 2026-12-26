require_relative '../test_helper'
require 'open3'
require 'rbconfig'
require 'stringio'

class PackedInferenceUnavailableTest < Minitest::Test
  def test_untrained_snapshot_raises_before_loading_native_dependency
    error = assert_raises(Classifier::NotFittedError) { Classifier::Bayes.new(:spam).packed_inference }
    assert_match(/no training data/, error.message)
  end

  def test_overridden_scoring_is_not_silently_replaced
    custom = Class.new(Classifier::Bayes) do
      def classifications(_text)
        { 'Custom' => 0.0 }
      end
    end
    assert_raises(ArgumentError) { custom.new(:spam).packed_inference }
  end

  def test_unsupported_packed_arena_version_falls_back
    script = <<~RUBY
      module OtherPackedArena
        def gem(name, *requirements)
          return super unless name == 'packed_arena'
          return true if Gem::Requirement.new(requirements).satisfied_by?(Gem::Version.new('0.4.0'))

          raise Gem::LoadError, 'packed_arena 0.4.0 is already activated'
        end
      end
      Kernel.prepend(OtherPackedArena)
      require 'classifier'
      bayes = Classifier::Bayes.new(:spam, :ham)
      bayes.train(spam: 'spam message')
      3.times { abort 'classification failed' unless bayes.classify('spam message') == 'Spam' }
      abort 'used an unsupported version' if bayes.instance_variable_get(:@packed_cache).scorer
    RUBY
    _out, err, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-e', script)

    assert_predicate status, :success?, err
  end

  def test_missing_native_extension_falls_back_for_ordinary_classification
    script = <<~RUBY
      module WithoutPackedArena
        class << self
          attr_accessor :attempts
        end
        self.attempts = 0

        def require(path)
          if path == 'packed_arena'
            WithoutPackedArena.attempts += 1
            raise LoadError, 'not installed'
          end

          super
        end
      end
      Kernel.prepend(WithoutPackedArena)
      require 'classifier'
      bayes = Classifier::Bayes.new(:spam, :ham)
      bayes.train(spam: 'spam message')
      abort 'first classification failed' unless bayes.classify('spam message') == 'Spam'
      abort 'loaded native backend eagerly' unless WithoutPackedArena.attempts.zero?

      abort 'fallback classification failed' unless bayes.classify('spam message') == 'Spam'
      abort 'native load not attempted' unless WithoutPackedArena.attempts == 1
      abort 'fallback not cached' unless bayes.instance_variable_get(:@packed_cache).scorer == false

      abort 'cached fallback classification failed' unless bayes.classify('spam message') == 'Spam'
      abort 'retried unavailable native backend' unless WithoutPackedArena.attempts == 1

      bayes.train(ham: 'meeting tomorrow')
      3.times { bayes.classify('meeting') }
      abort 'retried after training' unless WithoutPackedArena.attempts == 1
      begin
        bayes.packed_inference
        abort 'unexpected packed backend'
      rescue LoadError => e
        abort e.message unless e.message.include?("gem 'packed_arena', '~> 0.3.0'")
      end
    RUBY
    _out, err, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-e', script)

    assert_predicate status, :success?, err
  end

  def test_opaque_custom_tokenizer_cannot_be_snapshotted
    tokenizer = Object.new
    def tokenizer.tokenize(text) = text.split

    bayes = Classifier::Bayes.new(:spam, tokenizer: tokenizer)
    bayes.train(spam: 'spam message')

    assert_raises(Classifier::TokenizerError) { bayes.packed_inference }
    assert_equal 'Spam', bayes.classify('spam message')
  end
end

class PackedInferenceTest < Minitest::Test
  class PrefixTokenizer
    include Classifier::Tokenizer

    attr_accessor :prefix

    def initialize(prefix:)
      @prefix = prefix
    end

    def tokenize(text)
      text.downcase.split.map { |word| "#{prefix}#{word}" }
    end

    def config
      { 'prefix' => prefix }
    end
  end

  def setup
    require 'packed_arena'
    raise LoadError, 'PackedArena::FloatRows unavailable' unless defined?(PackedArena::FloatRows)

    @snapshots = []
  end

  def teardown
    @snapshots&.each(&:close)
  end

  def snapshot(bayes)
    bayes.packed_inference.tap { |packed| @snapshots << packed }
  end

  def train_model(**options)
    Classifier::Bayes.new(:spam, :ham, :empty, **options).tap do |bayes|
      bayes.train(spam: ['cheap deal deal today', 'win cash now'], ham: ['meeting today', 'report report tomorrow'])
    end
  end

  def assert_parity(bayes, packed, texts)
    texts.each do |text|
      expected = bayes.send(:ruby_scores, bayes.send(:tokenize, text).keys)

      assert_equal expected, bayes.classifications(text), text
      assert_equal expected, packed.classifications(text), text
      assert_equal bayes.classify(text), packed.classify(text), text
    end
    assert_equal bayes.classify_batch(texts), packed.classify_batch(texts)
  end

  def test_parity_unknown_repeated_empty_punctuation_and_zero_prior
    bayes = train_model

    assert_parity(bayes, snapshot(bayes), ['', '  ', 'cheap deal deal', 'unknownwords', 'meeting tomorrow!!!', 'today report'])
  end

  def test_ties_preserve_category_insertion_order
    bayes = Classifier::Bayes.new(:zebra, :apple)
    bayes.train(zebra: 'identical words', apple: 'identical words')
    packed = snapshot(bayes)

    assert_equal 'Zebra', packed.classify('identical words')
    assert_equal bayes.classifications('identical words'), packed.classifications('identical words')
  end

  def test_snapshot_is_independent_of_training_and_json_roundtrip
    bayes = train_model(min_word_length: 5)
    original = bayes.to_json
    packed = snapshot(bayes)
    restored = Classifier::Bayes.from_json(original)

    assert_equal original, bayes.to_json

    bayes.train(spam: 'meeting meeting tomorrow')
    bayes.untrain(ham: 'meeting today')
    bayes.remove_category(:empty)

    assert_parity(restored, packed, ['meeting', 'tomorrow today', 'unknown'])
    refute_respond_to packed, :train
    refute_respond_to packed, :save
  end

  def test_configurable_tokenizer_and_many_categories
    categories = (0...20).map { |i| "category#{i}" }
    tokenizer = Classifier::Tokenizer::Default.new(min_word_length: 1, stemmer: :porter2)
    bayes = Classifier::Bayes.new(categories, tokenizer: tokenizer)
    categories.each_with_index { |category, i| bayes.train(category, "computational linguistics term#{i} term#{i}") }
    packed = snapshot(bayes)

    assert_parity(bayes, packed, ['computations term13 unknown', 'x', '', 'term0 term19'])
  end

  def test_custom_tokenizer_configuration_is_copied
    tokenizer = PrefixTokenizer.new(prefix: 'terms-')
    bayes = train_model(tokenizer: tokenizer)
    original = Classifier::Bayes.from_json(bayes.to_json)
    packed = snapshot(bayes)
    tokenizer.prefix = 'modified-'

    assert_parity(original, packed, ['cheap deal', 'meeting report', '', 'unknown'])
  end

  def test_compensated_sum_above_native_batch_limit
    categories = (0...20).map { |i| "category#{i}" }
    bayes = Classifier::Bayes.new(categories)
    categories.each_with_index { |category, i| bayes.train(category, "example words term#{i} term#{i}") }
    packed = snapshot(bayes)
    # Span 3 and >1365 distinct terms exceed the native call's 4096-row limit.
    text = ((0...1500).map { |i| "unknown#{i}" } + %w[term0 example term19]).join(' ')

    assert_operator text.word_hash.keys.size, :>, 4096 / 3
    assert_equal bayes.classifications(text), packed.classifications(text)
  end

  def test_no_categories_maintains_empty_scores_and_classify_error
    packed = snapshot(Classifier::Bayes.new)

    assert_empty packed.classifications('words')
    error = assert_raises(StandardError) { packed.classify('words') }
    assert_equal 'No classifications available', error.message
  end

  def test_category_limit_rejects_without_truncating
    categories = (0...257).map { |i| "category#{i}" }
    bayes = Classifier::Bayes.new(categories)
    bayes.train(categories.first, 'words')
    assert_raises(ArgumentError) { bayes.packed_inference }
  end

  def cached_scorer(model)
    model.instance_variable_get(:@packed_cache).scorer
  end

  def assert_default_parity(model, text = 'cheap deal meeting')
    expected = model.send(:ruby_scores, model.send(:tokenize, text).keys)

    assert_equal expected, model.classifications(text)
    assert_equal Classifier::Bayes.best_label(expected), model.classify(text)
  end

  def test_default_cache_is_lazy_reused_and_invalidated_by_every_training_path
    bayes = train_model

    assert_nil cached_scorer(bayes)
    assert_default_parity(bayes)
    cached = cached_scorer(bayes)

    assert_instance_of Classifier::Bayes::PackedInference, cached
    assert_default_parity(bayes, 'meeting tomorrow')
    assert_same cached, cached_scorer(bayes)

    [
      -> { bayes.train(:ham, 'cheap cheap deal') },
      -> { bayes.untrain(:ham, 'cheap cheap deal') },
      -> { bayes.train_batch(:ham, ['cheap deal', 'deal today']) },
      -> { bayes.train_from_stream(:spam, StringIO.new("meeting tomorrow\n")) },
      -> { bayes.train_spam('new words') },
      -> { bayes.untrain_spam('new words') },
      -> { bayes.remove_category(:empty) }
    ].each do |mutation|
      old = cached_scorer(bayes)
      mutation.call

      assert_predicate old, :closed?
      assert_nil cached_scorer(bayes)
      assert_default_parity(bayes)
      refute_same old, cached_scorer(bayes)
    end
  end

  def test_one_shot_and_first_after_training_do_not_build_native_cache
    bayes = train_model
    expected = bayes.send(:ruby_scores, bayes.send(:tokenize, 'cheap').keys)

    assert_equal expected, bayes.classifications('cheap')
    assert_nil cached_scorer(bayes)
    assert_equal expected, bayes.classifications('cheap')
    assert_instance_of Classifier::Bayes::PackedInference, cached_scorer(bayes)
    previous = cached_scorer(bayes)
    bayes.train(:ham, 'cheap')

    assert_predicate previous, :closed?
    assert_equal bayes.send(:ruby_scores, bayes.send(:tokenize, 'cheap').keys), bayes.classifications('cheap')
    assert_nil cached_scorer(bayes)
  end

  def test_lazy_native_cache_only_stores_queried_known_terms
    bayes = train_model
    bayes.classifications('unrecognized')
    bayes.classifications('unrecognized')
    cache = cached_scorer(bayes).instance_variable_get(:@word_rows)

    assert_empty cache
    assert_default_parity(bayes, 'cheap')
    assert_equal 1, cache.size
    assert_default_parity(bayes, 'unknownword unknownother')
    assert_equal 1, cache.size
    assert_default_parity(bayes, 'meeting cheap')
    assert_equal 2, cache.size
  end

  def test_default_uses_live_tokenizer_without_snapshotting_it
    tokenizer = PrefixTokenizer.new(prefix: 'terms-')
    bayes = train_model(tokenizer: tokenizer)

    assert_default_parity(bayes)
    scorer = cached_scorer(bayes)
    tokenizer.prefix = 'modified-'

    assert_default_parity(bayes)
    assert_same scorer, cached_scorer(bayes)
  end

  def test_default_does_not_cache_externally_mutable_category_hashes
    bayes = train_model

    assert_default_parity(bayes)
    old = cached_scorer(bayes)
    counts = bayes.add_category(:spam)

    assert_predicate old, :closed?
    counts[:cheap] = 500

    assert_default_parity(bayes)
    assert_nil cached_scorer(bayes)
    bayes.add_category(:new_category)

    assert_default_parity(bayes)
  end

  def test_copy_disables_same_cache_without_stale_scores
    bayes = train_model

    assert_default_parity(bayes)
    old = cached_scorer(bayes)
    duplicate = bayes.dup

    assert_predicate old, :closed?
    duplicate.train(:ham, 'cheap deal')

    assert_default_parity(bayes)
    assert_default_parity(duplicate)
    assert_nil cached_scorer(bayes)
    assert_nil cached_scorer(duplicate)
  end

  def test_copy_inside_synchronize_does_not_deadlock
    bayes = Classifier::Bayes.new(:spam, :ham)
    bayes.train(spam: 'cheap prizes', ham: 'meeting tomorrow')
    2.times { bayes.classify('cheap') }

    refute_nil cached_scorer(bayes)
    duplicate = bayes.synchronize { bayes.dup }

    assert_nil cached_scorer(bayes)
    assert_nil cached_scorer(duplicate)
    assert_equal bayes.classifications('cheap'), duplicate.classifications('cheap')
  end

  def test_serialization_rebuilds_cache_and_reload_invalidates
    bayes = train_model

    assert_default_parity(bayes)
    old = cached_scorer(bayes)
    json = Classifier::Bayes.from_json(bayes.to_json)
    marshaled = Marshal.load(Marshal.dump(bayes))
    [json, marshaled].each do |restored|
      assert_nil cached_scorer(restored)
      assert_default_parity(restored)
      refute_same old, cached_scorer(restored)
    end
    bayes.send(:restore_from_json, train_model.to_json)

    assert_predicate old, :closed?
    assert_nil cached_scorer(bayes)
    assert_default_parity(bayes)
  end

  def test_default_falls_back_for_large_models
    bayes = Classifier::Bayes.new((0...257).map { |i| "category#{i}" })
    bayes.train('category0', 'words')

    assert_default_parity(bayes, 'words')
    assert_nil cached_scorer(bayes)
  end

  def test_close_is_idempotent_and_use_after_close_rejected
    packed = snapshot(train_model)

    refute_predicate packed, :closed?
    assert_raises(TypeError) { packed.dup }
    assert_raises(TypeError) { packed.clone }
    packed.close
    packed.close

    assert_predicate packed, :closed?
    assert_raises(IOError) { packed.classifications('test') }
  end
end
