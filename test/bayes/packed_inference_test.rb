require_relative '../test_helper'
require 'open3'
require 'rbconfig'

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

  def test_optional_dependency_is_loaded_only_for_packed_inference_and_missing_is_clear
    script = <<~RUBY
      module WithoutPackedArena
        def require(path)
          raise LoadError, 'not installed' if path == 'packed_arena'

          super
        end
      end
      Kernel.prepend(WithoutPackedArena)
      require 'classifier'
      bayes = Classifier::Bayes.new(:spam, :ham)
      bayes.train(spam: 'spam message')
      abort unless bayes.classify('spam message') == 'Spam'
      begin
        bayes.packed_inference
        abort 'unexpected packed backend'
      rescue LoadError => e
        abort e.message unless e.message.include?('packed_arena') && e.message.include?('FloatRows')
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
    begin
      require 'packed_arena'
      raise LoadError, 'PackedArena::FloatRows unavailable' unless defined?(PackedArena::FloatRows)
    rescue LoadError => e
      raise e if ENV['REQUIRE_PACKED_ARENA'] == '1'

      skip 'Optional packed_arena FloatRows extension not installed'
    end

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
      assert_equal bayes.classifications(text), packed.classifications(text), text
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
