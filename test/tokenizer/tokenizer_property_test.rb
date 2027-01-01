require_relative '../test_helper'
require 'rantly'

# Property-based coverage for the tokenization stack: String#word_hash and
# String#clean_word_hash, Classifier::Tokenizer::Default and ::NGram, and the
# pure-Ruby and C stemmers. Each generated property runs at least 50 seeded
# cases and reports the seed, case number, and input when a case fails.
class TokenizerPropertyTest < Minitest::Test
  DEFAULT_CASES = 50
  CASES = [Integer(ENV.fetch('CONTRACT_PROPERTY_CASES', DEFAULT_CASES)), DEFAULT_CASES].max
  DEFAULT_SEED = 20_261_229
  BASE_SEED = Integer(ENV.fetch('CONTRACT_PROPERTY_SEED', DEFAULT_SEED))

  MIN_WORD_LENGTHS = (1..5)
  STEM_ALGORITHMS = %i[porter porter2].freeze
  NGRAM_RANGES = [[1, 1], [1, 2], [2, 2], [2, 3], [1, 3]].freeze
  DEFAULT_TOKENIZER_VARIANTS = [
    [true, :porter], [true, :porter2], [false, :porter], [false, :porter2]
  ].freeze

  # Word pools covering the input categories the properties exercise: English
  # words, mixed case, stop words, short words, digits, punctuation, accented
  # Latin letters, Japanese, Cyrillic, combining characters, and emoji.
  WORD_POOLS = {
    english: %w[apple apply banana meeting project schedule analyses running runner generously relational relations],
    uppercase: %w[APPLE Apply bANANA MEETING pRoJeCt SCHEDULE ANALYSES RUNNING Generously],
    stop_words: %w[the and of to in is it for on with as by at from],
    short_words: %w[a ab abc xy z q],
    digits: %w[123 42 2026 a1 v2 x9y 0 007],
    punctuation: ['!!!', '...', '?(),', "don't", 'foo-bar', 'C++', '#ruby', '&', '@lucas', '(test)', '[x]', 'a,b'],
    accented: %w[café naïve résumé über façade àéîõü ÉCOLE],
    japanese: %w[東京 日本語 カタカナ ひらがな 漢字],
    cyrillic: %w[привет Москва ёжик],
    combining: %w[école café ñ ǟ ộ],
    emoji: ['😀', '🚀', '👍🏽', '👨‍👩‍👧‍👦', '🎉🎉']
  }.freeze
  ALL_WORDS = WORD_POOLS.values.flatten.freeze

  PUNCTUATION_ONLY = ['!!!', '...', '?(),', '---', '@#$%^&', '[]{}', ';;;', '***'].freeze
  WHITESPACE_SEPARATORS = [' ', ' ', ' ', '  ', "\t", "\n", " \t "].freeze
  EDGE_TEXTS = ['', '   ', "\t\n", '!!!', '...', '?!.,;', '😀', '😀🚀', '...!!!...'].freeze
  STEM_WORDS = (ALL_WORDS + %w[
    internationalization antidisestablishmentarianism pseudoantiestablishmentarianism xyzzy
  ]).freeze
  STEMMER_EDGE_INPUTS = [
    "\0", "\0abc", "abc\0", "abc\0def", "running\0ignored", "café\0ignored",
    "\xFF\x00\xFE".b, "\x00\x00".b, 'a'.b, (1..255).to_a.pack('C*')
  ].freeze
  LEADING_NUL_INPUTS = ["\0", "\0abc", "\0\0x"].freeze
  INVALID_UTF8_INPUTS = [
    "\xFF".b, "caf\xE9".b, "abc\xC3".b, "hello \x80 world".b, "\xF0\x9F\x92".b
  ].freeze

  # Returns a fixed token list so term_counts can be exercised directly.
  class FixedTokenizer
    include Classifier::Tokenizer

    def initialize(tokens)
      @tokens = tokens
    end

    def tokenize(_text)
      @tokens
    end
  end

  def test_property_case_count_is_at_least_fifty
    assert_operator CASES, :>=, 50
  end

  def test_word_hash_and_clean_word_hash_are_deterministic
    CASES.times do |index|
      run_property_case('word hash determinism', index) do |context|
        text = generated_text(index)
        min_word_length = Rantly { range(1, 5) }
        context.call(text: text, min_word_length: min_word_length)
        snapshot = snapshot_string(text)
        frozen = text.dup.freeze

        assert_hash_properties(text, min_word_length)
        assert_hash_properties(frozen, min_word_length)
        assert_string_unchanged(text, snapshot)
        assert_string_unchanged(frozen, snapshot)
        assert_predicate frozen, :frozen?
      end
    end
  end

  def test_default_tokenizer_is_deterministic_with_both_stemmers_and_symbols
    CASES.times do |index|
      run_property_case('default tokenizer determinism', index) do |context|
        text = generated_text(index)
        min_word_length = Rantly { range(1, 5) }
        context.call(text: text, min_word_length: min_word_length)
        snapshot = snapshot_string(text)

        DEFAULT_TOKENIZER_VARIANTS.each do |symbols, stemmer|
          tokenizer = default_tokenizer(min_word_length, symbols, stemmer)
          first = tokenizer.tokenize(text)
          second = tokenizer.tokenize(text.dup.freeze)

          assert_equal first, second
          assert_valid_tokens(first)
          assert_term_hash_valid(Classifier::Tokenizer.term_counts(tokenizer, text))
        end

        assert_string_unchanged(text, snapshot)
      end
    end
  end

  def test_ngram_tokenizer_is_deterministic
    CASES.times do |index|
      run_property_case('ngram tokenizer determinism', index) do |context|
        text = generated_text(index)
        min_word_length = Rantly { range(1, 5) }
        range = Rantly { choose(*NGRAM_RANGES) }
        symbols = Rantly { boolean }
        stemmer = Rantly { choose(*STEM_ALGORITHMS) }
        context.call(text: text, min_word_length: min_word_length, range: range, symbols: symbols, stemmer: stemmer)
        base = default_tokenizer(min_word_length, symbols, stemmer)
        tokenizer = Classifier::Tokenizer::NGram.new(range: range, base: base)
        snapshot = snapshot_string(text)

        first = tokenizer.tokenize(text)
        second = tokenizer.tokenize(text.dup.freeze)

        assert_equal first, second
        assert_valid_tokens(first)
        assert_term_hash_valid(Classifier::Tokenizer.term_counts(tokenizer, text))
        assert_string_unchanged(text, snapshot)
      end
    end
  end

  def test_tokenization_is_insensitive_to_whitespace
    CASES.times do |index|
      run_property_case('whitespace insensitivity', index) do |context|
        text = generated_spaced_text(index)
        variants = whitespace_variants(text)
        ngram_options = {
          range: Rantly { choose(*NGRAM_RANGES) },
          min_word_length: Rantly { range(1, 5) },
          symbols: Rantly { boolean },
          stemmer: Rantly { choose(*STEM_ALGORITHMS) }
        }
        context.call(text: text, variants: variants, ngram: ngram_options)

        MIN_WORD_LENGTHS.each do |min_word_length|
          assert_word_hash_whitespace_insensitivity(text, variants, min_word_length)
          assert_default_tokenize_whitespace_insensitivity(variants, min_word_length)
        end
        assert_ngram_whitespace_insensitivity(text, variants, ngram_options)
      end
    end
  end

  def test_term_counts_drops_empty_terms_from_custom_tokenizer
    CASES.times do |index|
      run_property_case('term_counts custom tokenizer', index) do |context|
        tokens = Rantly { array(range(0, 10)) { choose('', '', 'alpha', 'beta', 'gamma', 'alpha', 'delta') } }
        context.call(tokens: tokens)

        counts = Classifier::Tokenizer.term_counts(FixedTokenizer.new(tokens), 'ignored text')
        expected = Hash.new(0)
        tokens.each { |token| expected[token.to_sym] += 1 unless token.empty? }

        assert_equal expected, counts
        assert_equal expected.keys, counts.keys
        assert_term_hash_valid(counts)
      end
    end
  end

  def test_invalid_utf8_raises_argument_error_in_built_in_tokenizers
    CASES.times do |index|
      run_property_case('invalid UTF-8 rejected', index) do |context|
        text = generated_invalid_utf8(index)
        context.call(text: text)

        assert_invalid_utf8_rejected(text)
      end
    end
  end

  def test_valid_unicode_inputs_are_safe_and_preserve_frozen_strings
    CASES.times do |index|
      run_property_case('Unicode safety', index) do |context|
        text = generated_unicode_text(index)
        min_word_length = Rantly { range(1, 5) }
        context.call(text: text, min_word_length: min_word_length)
        snapshot = snapshot_string(text)
        frozen = text.dup.freeze

        DEFAULT_TOKENIZER_VARIANTS.each do |symbols, stemmer|
          tokenizer = default_tokenizer(min_word_length, symbols, stemmer)
          tokens = tokenizer.tokenize(frozen)

          assert_valid_tokens(tokens)
          assert_equal tokenizer.tokenize(text), tokens
        end
        assert_valid_tokens(Classifier::Tokenizer::NGram.new.tokenize(frozen))
        assert_term_hash_valid(frozen.word_hash(min_word_length))
        assert_term_hash_valid(frozen.clean_word_hash(min_word_length))
        assert_string_unchanged(text, snapshot)
        assert_string_unchanged(frozen, snapshot)
        assert_predicate frozen, :frozen?
      end
    end
  end

  def test_default_tokenizer_agrees_with_word_hash
    CASES.times do |index|
      run_property_case('default tokenizer vs word_hash', index) do |context|
        text = generated_text(index)
        context.call(text: text)

        MIN_WORD_LENGTHS.each do |min_word_length|
          symbols_counts = Classifier::Tokenizer.term_counts(
            default_tokenizer(min_word_length, true, :porter), text
          )
          plain_counts = Classifier::Tokenizer.term_counts(
            default_tokenizer(min_word_length, false, :porter), text
          )

          assert_equal text.word_hash(min_word_length), symbols_counts
          assert_equal text.clean_word_hash(min_word_length), plain_counts
        end
      end
    end
  end

  def test_edge_texts_with_every_minimum_word_length
    EDGE_TEXTS.each do |text|
      MIN_WORD_LENGTHS.each do |min_word_length|
        assert_edge_text_properties(text, min_word_length)
      end
    end
  end

  def test_word_and_symbol_passes_split_cafe_with_accent
    STEM_ALGORITHMS.each do |stemmer|
      assert_equal %w[caf É], default_tokenizer(1, true, stemmer).tokenize('CAFÉ')
      assert_equal %w[caf], default_tokenizer(1, false, stemmer).tokenize('CAFÉ')
    end
    assert_equal({ caf: 1, É: 1 }, 'CAFÉ'.word_hash(1))
    assert_equal({ caf: 1 }, 'CAFÉ'.clean_word_hash(1))
  end

  def test_pure_ruby_stemmer_properties
    CASES.times do |index|
      run_property_case('pure Ruby stemmer properties', index) do |context|
        inputs = generated_stemmer_inputs
        context.call(inputs: inputs)

        inputs.each { |input| assert_pure_ruby_stemmer_properties(input) }
      end
    end
  end

  def test_c_and_pure_ruby_stemmers_agree
    if Classifier::Stemmer.backend == :native
      assert Classifier::Stemmer.const_defined?(:Native, false),
             'Classifier::Stemmer.backend is :native, so Classifier::Stemmer::Native must be loaded'
    else
      skip 'the C stemmer extension is not loaded; the pure-Ruby stemmer properties still run'
    end

    CASES.times do |index|
      run_property_case('C and Ruby stemmer agreement', index) do |context|
        inputs = generated_stemmer_inputs
        context.call(inputs: inputs)

        inputs.each { |input| assert_native_and_pure_ruby_agree(input) }
      end
    end
  end

  def test_stemmers_use_only_bytes_before_first_nul
    stemmer_backends.each do |name, backend|
      ["\0", "\0abc", "abc\0def", "running\0ignored", "café\0ignored", "\xFF\xFE\0tail".b].each do |input|
        prefix = bytes_before_first_nul(input)

        STEM_ALGORITHMS.each do |algorithm|
          assert_equal backend.public_send(algorithm, prefix), backend.public_send(algorithm, input),
                       "#{name} #{algorithm} did not stop at the first NUL for #{input.inspect}"
        end
      end
      LEADING_NUL_INPUTS.each do |input|
        STEM_ALGORITHMS.each do |algorithm|
          assert_equal '', backend.public_send(algorithm, input),
                       "#{name} #{algorithm} did not return an empty stem for #{input.inspect}"
        end
      end
    end
  end

  private

  def run_property_case(property, index)
    case_seed = BASE_SEED + index
    continuation_seed = Kernel.rand(1 << 64)
    Kernel.srand(case_seed)
    context = nil
    yield ->(value) { context = value }
  rescue Minitest::Skip
    raise
  rescue Minitest::Assertion => e
    details = property_failure_details(property, index, case_seed, context)
    warn details
    raise Minitest::Assertion, "#{details}: #{e.message}", e.backtrace
  rescue StandardError => e
    details = property_failure_details(property, index, case_seed, context)
    warn details
    raise e, "#{details}: #{e.class}: #{e.message}", e.backtrace
  ensure
    Kernel.srand(continuation_seed) if continuation_seed
  end

  def property_failure_details(property, index, case_seed, context)
    "#{property} failed: seed=#{BASE_SEED} case=#{index} case_seed=#{case_seed} input=#{context.inspect}"
  end

  def generated_text(index)
    case index % 12
    when 0 then ''
    when 1 then punctuation_only_text
    when 2 then whitespace_only_text
    when 3 then repeated_words_text
    else mixed_text
    end
  end

  def mixed_text
    Rantly do
      count = range(0, 10)
      parts = array(count) { choose(*ALL_WORDS) }
      text = +''
      text << choose(*WHITESPACE_SEPARATORS) if boolean
      parts.each_with_index do |part, i|
        text << choose(*WHITESPACE_SEPARATORS) unless i.zero?
        text << part
      end
      text << choose(*WHITESPACE_SEPARATORS) if boolean
      text
    end
  end

  def punctuation_only_text
    Rantly { array(range(1, 4)) { choose(*PUNCTUATION_ONLY) }.join(' ') }
  end

  def whitespace_only_text
    Rantly { choose(' ', '  ', "\t", "\n", " \t\n ") }
  end

  def repeated_words_text
    first = Rantly { choose(*ALL_WORDS) }
    second = Rantly { choose(*ALL_WORDS) }
    "#{first} #{first} #{second} #{first}"
  end

  def generated_spaced_text(index)
    case index % 10
    when 0 then ''
    when 1 then '!!! ... ?(),'
    else
      Rantly do
        count = range(0, 10)
        array(count) { choose(*ALL_WORDS) }.join(' ')
      end
    end
  end

  def whitespace_variants(text)
    [
      text,
      "  \t#{text}\n\n ",
      text.gsub(' ', '  '),
      text.gsub(' ', "\t"),
      text.gsub(' ', "\n"),
      text.gsub(' ', " \t\n ")
    ]
  end

  def generated_unicode_text(index)
    unicode_pools = %i[accented japanese cyrillic combining emoji]
    pool = unicode_pools[index % unicode_pools.size]
    required = Rantly { choose(*WORD_POOLS[pool]) }
    rest = Rantly do
      count = range(0, 5)
      array(count) { choose(*ALL_WORDS) }
    end
    ([required] + rest).join(Rantly { choose(' ', '  ', "\t", "\n") })
  end

  def generated_invalid_utf8(index)
    return INVALID_UTF8_INPUTS[index % INVALID_UTF8_INPUTS.size].dup.force_encoding(Encoding::UTF_8) if (index % 3).zero?

    bytes = Rantly { array(range(1, 10)) { range(0, 255) } }.pack('C*')
    (bytes + "\xFF".b).force_encoding(Encoding::UTF_8)
  end

  def generated_stemmer_inputs
    inputs = [Rantly { choose(*STEM_WORDS) }]
    raw = Rantly { array(range(0, 24)) { range(0, 255) } }.pack('C*')
    inputs << raw
    with_nul = raw.dup
    with_nul.insert([Rantly { range(0, 24) }, raw.bytesize].min, "\0")
    inputs << with_nul
    inputs << STEMMER_EDGE_INPUTS[Rantly { range(0, STEMMER_EDGE_INPUTS.size - 1) }]
    inputs
  end

  def default_tokenizer(min_word_length, symbols, stemmer)
    Classifier::Tokenizer::Default.new(min_word_length: min_word_length, symbols: symbols, stemmer: stemmer)
  end

  def snapshot_string(string)
    { bytes: string.b.dup, encoding: string.encoding }
  end

  def assert_string_unchanged(string, snapshot)
    assert_equal snapshot[:bytes], string.b
    assert_equal snapshot[:encoding], string.encoding
  end

  def assert_hash_properties(text, min_word_length)
    %i[word_hash clean_word_hash].each do |method_name|
      first = text.public_send(method_name, min_word_length)
      second = text.public_send(method_name, min_word_length)

      assert_equal first, second
      assert_equal first.keys, second.keys
      assert_equal first.values, second.values
      assert_term_hash_valid(first)
    end
  end

  def assert_term_hash_valid(counts)
    assert_kind_of Hash, counts
    counts.each do |term, count|
      assert_kind_of Symbol, term
      refute_empty term.to_s
      assert_kind_of Integer, count
      assert_predicate count, :positive?
      assert_valid_utf8_bytes(term.to_s)
    end
  end

  def assert_valid_tokens(tokens)
    assert_kind_of Array, tokens
    tokens.each do |token|
      assert_kind_of String, token
      refute_empty token
      assert_valid_utf8_bytes(token)
    end
  end

  def assert_valid_utf8_bytes(string)
    copy = string.b.dup.force_encoding(Encoding::UTF_8)

    assert_predicate copy, :valid_encoding?, "bytes are not valid UTF-8: #{string.inspect}"
  end

  def assert_word_hash_whitespace_insensitivity(text, variants, min_word_length)
    %i[word_hash clean_word_hash].each do |method_name|
      baseline = text.public_send(method_name, min_word_length)

      variants.each { |variant| assert_equal baseline, variant.public_send(method_name, min_word_length) }
    end
  end

  def assert_default_tokenize_whitespace_insensitivity(variants, min_word_length)
    DEFAULT_TOKENIZER_VARIANTS.each do |symbols, stemmer|
      tokenizer = default_tokenizer(min_word_length, symbols, stemmer)
      baseline = tokenizer.tokenize(variants.first)

      variants.each { |variant| assert_equal baseline, tokenizer.tokenize(variant) }
    end
  end

  def assert_ngram_whitespace_insensitivity(text, variants, options)
    base = default_tokenizer(options[:min_word_length], options[:symbols], options[:stemmer])
    tokenizer = Classifier::Tokenizer::NGram.new(range: options[:range], base: base)
    baseline = tokenizer.tokenize(text)

    variants.each { |variant| assert_equal baseline, tokenizer.tokenize(variant) }
  end

  def assert_invalid_utf8_rejected(text)
    refute_predicate text, :valid_encoding?
    operations = [
      -> { text.word_hash(3) },
      -> { text.clean_word_hash(3) },
      -> { text.clean_word_hash(1) },
      -> { Classifier::Tokenizer::Default.new(symbols: true).tokenize(text) },
      -> { Classifier::Tokenizer::Default.new(symbols: false, stemmer: :porter2).tokenize(text) },
      -> { Classifier::Tokenizer::NGram.new.tokenize(text) }
    ]

    operations.each { |operation| assert_raises(ArgumentError) { operation.call } }
  end

  def assert_edge_text_properties(text, min_word_length)
    DEFAULT_TOKENIZER_VARIANTS.each do |symbols, stemmer|
      tokenizer = default_tokenizer(min_word_length, symbols, stemmer)

      assert_valid_tokens(tokenizer.tokenize(text))
      assert_term_hash_valid(Classifier::Tokenizer.term_counts(tokenizer, text))
    end
    assert_equal text.word_hash(min_word_length),
                 Classifier::Tokenizer.term_counts(default_tokenizer(min_word_length, true, :porter), text)
    assert_equal text.clean_word_hash(min_word_length),
                 Classifier::Tokenizer.term_counts(default_tokenizer(min_word_length, false, :porter), text)
    ngram = Classifier::Tokenizer::NGram.new(base: default_tokenizer(min_word_length, true, :porter2))

    assert_valid_tokens(ngram.tokenize(text))
  end

  def assert_pure_ruby_stemmer_properties(input)
    prefix = bytes_before_first_nul(input)
    STEM_ALGORITHMS.each do |algorithm|
      stem = Classifier::Stemmer::PureRuby.public_send(algorithm, input)

      assert_instance_of String, stem
      assert_equal Encoding::BINARY, stem.encoding
      assert_operator stem.bytesize, :<=, input.bytesize
      assert_equal Classifier::Stemmer::PureRuby.public_send(algorithm, prefix), stem
    end
  end

  def assert_native_and_pure_ruby_agree(input)
    STEM_ALGORITHMS.each do |algorithm|
      pure = Classifier::Stemmer::PureRuby.public_send(algorithm, input)
      native = Classifier::Stemmer::Native.public_send(algorithm, input)

      assert_equal pure.bytes, native.bytes
      assert_equal pure.encoding, native.encoding
      assert_equal Encoding::BINARY, native.encoding
      assert_operator native.bytesize, :<=, input.bytesize
    end
  end

  def stemmer_backends
    backends = { PureRuby: Classifier::Stemmer::PureRuby }
    backends[:Native] = Classifier::Stemmer::Native if Classifier::Stemmer.backend == :native
    backends
  end

  def bytes_before_first_nul(input)
    binary = input.b
    nul = binary.index("\0")
    nul ? binary.byteslice(0, nul) : binary
  end
end
