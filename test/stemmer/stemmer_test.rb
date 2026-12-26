require_relative '../test_helper'

# Checks classifier's stemmers against test/fixtures/stemmer/words.tsv:
# Porter against fast-stemmer 1.0.2, the gem classifier used before, and
# Porter2 against Snowball's libstemmer 2.2.0. Both the loaded backend and
# the pure-Ruby code are checked, so a run without the C extension (as in
# CI) and a run with it cover both.
class StemmerTest < Minitest::Test
  FIXTURE = File.expand_path('../fixtures/stemmer/words.tsv', __dir__)

  ROWS = File.readlines(FIXTURE, chomp: true, encoding: 'BINARY')
             .reject { |line| line.start_with?('#') }
             .map { |line| line.split("\t", -1) }
             .freeze

  STEMMERS = {
    'Classifier::Stemmer.porter' => [1, ->(w) { Classifier::Stemmer.porter(w) }],
    'Classifier::Stemmer::Porter (pure Ruby)' => [1, ->(w) { Classifier::Stemmer::Porter.stem(w) }],
    'String#stem' => [1, lambda(&:stem)],
    'Classifier::Stemmer.porter2' => [2, ->(w) { Classifier::Stemmer.porter2(w) }],
    'Classifier::Stemmer::Porter2 (pure Ruby)' => [2, ->(w) { Classifier::Stemmer::Porter2.stem(w) }]
  }.freeze

  def test_fixture_is_large
    assert_operator ROWS.size, :>, 10_000
    assert(ROWS.all? { |row| row.size == 3 })
  end

  STEMMERS.each do |name, (column, stemmer)|
    define_method("test_#{name.downcase.gsub(/\W+/, '_')}_matches_the_fixture") do
      wrong = ROWS.filter_map do |row|
        word = row[0].dup.force_encoding('UTF-8')
        got = stemmer.call(word)
        "#{word.inspect}: #{got.inspect}, want #{row[column].inspect}" unless got == row[column]
      end

      assert_empty wrong.first(20), "#{name}: #{wrong.size} of #{ROWS.size} words differ"
    end
  end

  def test_known_stems
    assert_equal 'run', 'running'.stem
    assert_equal 'gener', 'generously'.stem
    assert_equal 'generous', Classifier::Stemmer.porter2('generously')
    assert_equal 'cat', Stemmer.stem_word('cats')
    assert_equal 'fair', Classifier::Stemmer.stem('fairly', :porter2)
    assert_equal 'fairli', Classifier::Stemmer.stem('fairly')
  end

  # fast-stemmer returned a new binary String holding the word up to its
  # first NUL. Every stemmer here does the same.
  def test_results_are_new_binary_strings
    each_stemmer do |name, stemmer|
      word = 'running'.dup
      result = stemmer.call(word)

      assert_equal Encoding::BINARY, result.encoding, name
      refute_same word, result, name
      refute_predicate result, :frozen?, name
      assert_equal 'running', word, name
      assert_equal '', stemmer.call(''), name
      assert_equal 'ab', stemmer.call("ab\0cdes"), name
      assert_equal 'run', stemmer.call('running'.freeze), name
      assert_equal 'RUNNING', stemmer.call('RUNNING'), name
    end
  end

  def test_non_strings_raise_type_error
    each_stemmer do |name, stemmer|
      [nil, 123, :running, 1.5, [], {}, Object.new, true, false].each do |value|
        assert_raises(TypeError, "#{name}: #{value.inspect}") { stemmer.call(value) }
      end
    end
  end

  def test_objects_that_convert_to_a_string_are_stemmed
    word = Object.new
    def word.to_str = 'running'

    each_stemmer { |name, stemmer| assert_equal 'run', stemmer.call(word), name }
  end

  # Beyond the plain case: frozen and binary conversions work, the
  # converted string ends at its first NUL, a conversion that is not a
  # String is refused, and an exception from #to_str reaches the caller.
  def test_edge_case_to_str_conversions
    each_stemmer do |name, stemmer|
      assert_equal 'run', stemmer.call(to_str_word('running'.freeze)), name
      assert_equal 'run', stemmer.call(to_str_word('running'.b)), name
      assert_equal 'run', stemmer.call(to_str_word("run\0ning")), name

      [42, nil, :running].each do |value|
        assert_raises(TypeError, "#{name}: to_str returned #{value.inspect}") do
          stemmer.call(to_str_word(value))
        end
      end

      assert_raises(ArgumentError, name) { stemmer.call(exploding_to_str_word) }
    end
  end

  # Edge-case inputs: every stemmer passes through what it cannot stem,
  # on both algorithms and both backends.
  def test_edge_case_empty_and_whitespace_inputs
    each_stemmer do |name, stemmer|
      # Empty and whitespace-only input comes back unchanged.
      assert_equal '', stemmer.call(''), name
      assert_equal '   ', stemmer.call('   '), name
      assert_equal "\t\n ", stemmer.call("\t\n "), name
    end
  end

  def test_edge_case_short_words_and_punctuation
    each_stemmer do |name, stemmer|
      # One- and two-character words are below any stem rule.
      assert_equal 'a', stemmer.call('a'), name
      assert_equal 'ab', stemmer.call('ab'), name

      # Punctuation is not a stem rule; it passes through with the word.
      assert_equal '!', stemmer.call('!'), name
      assert_equal '...', stemmer.call('...'), name
      assert_equal 'hello!', stemmer.call('hello!'), name
    end
  end

  def test_edge_case_case_and_non_ascii_inputs
    each_stemmer do |name, stemmer|
      # Only lower-case ASCII letters are stemmed; callers downcase first.
      assert_equal 'RUNNING', stemmer.call('RUNNING'), name
      assert_equal 'Run', stemmer.call('Running'), name

      # Non-ASCII input comes back as the same bytes, binary-encoded.
      %w[café über].each do |word|
        result = stemmer.call(word)

        assert_equal word.b, result, name
        assert_equal Encoding::BINARY, result.encoding, name
      end
    end
  end

  def test_edge_case_frozen_inputs
    each_stemmer do |name, stemmer|
      # Frozen input is fine; the result is a new, unfrozen String.
      frozen = 'running'.freeze
      result = stemmer.call(frozen)

      assert_equal 'run', result, name
      refute_predicate result, :frozen?, name
      assert_equal 'running', frozen, name
      assert_equal 'café'.b, stemmer.call('café'.freeze), name
    end
  end

  # fast-stemmer measured the word with strlen, so a NUL byte ended it.
  # Both stemmers cut the word at its first NUL before stemming, on either
  # algorithm and either backend.
  def test_edge_case_nul_bytes_end_the_word
    each_stemmer do |name, stemmer|
      # A leading NUL leaves nothing to stem.
      assert_equal '', stemmer.call("\0abc"), name
      assert_equal '', stemmer.call("\0"), name

      # Otherwise only the bytes before the NUL are stemmed.
      assert_equal 'run', stemmer.call("run\0ning"), name
      assert_equal stemmer.call('running'), stemmer.call("running\0ignored"), name
      assert_equal stemmer.call('ies'), stemmer.call("ies\0ignored"), name
    end
  end

  # fast-stemmer took time quadratic in the length of a run of y's: about 7
  # seconds for 100,000 of them.
  def test_a_long_run_of_y_is_quick
    word = "#{'y' * 100_000}ing"
    each_stemmer do |name, stemmer|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      stemmer.call(word)

      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3, name
    end
  end

  def test_unknown_algorithm_raises
    error = assert_raises(ArgumentError) { Classifier::Stemmer.stem('running', :lancaster) }
    assert_match(/unknown stemmer :lancaster/, error.message)
  end

  def test_backend
    assert_includes %i[native ruby], Classifier::Stemmer.backend
  end

  # The pure-Ruby stemmers agree with the C extension on the edge inputs
  # below: the same stems, and the same error classes on the same inputs,
  # on both algorithms. The test skips when the C extension is not loaded
  # (not compiled, or forced off with CLASSIFIER_PURE_RUBY_STEMMER), since
  # there is no second backend to compare against.
  def test_both_backends_agree_on_edge_inputs
    skip 'the C extension is not loaded' unless defined?(Classifier::Stemmer::Native)

    inputs = [
      '', 'a', 'ab', 'abc', '   ', "\t\n ", 'running'.freeze,
      'running', 'RUNNING', 'Run', 'über', 'café', '!', '...', 'hello!',
      "running\0ignored", "\0abc", "\0", "ab\0cdes", "ies\0ignored", "run\0ning",
      to_str_word('running'), to_str_word('running'.freeze), to_str_word('running'.b),
      to_str_word('café'), to_str_word("run\0ning"),
      to_str_word(42), to_str_word(nil), to_str_word(:running),
      exploding_to_str_word,
      nil, 123, :running, 1.5, [], {}, Object.new, true, false
    ]

    %i[porter porter2].each do |algo|
      inputs.each do |input|
        assert_equal stem_outcome(Classifier::Stemmer::PureRuby, algo, input),
                     stem_outcome(Classifier::Stemmer::Native, algo, input),
                     "#{algo}(#{input.inspect})"
      end
    end
  end

  private

  # An object whose #to_str returns +value+.
  def to_str_word(value)
    Object.new.tap { |word| word.define_singleton_method(:to_str) { value } }
  end

  # An object whose #to_str raises.
  def exploding_to_str_word
    Object.new.tap do |word|
      word.define_singleton_method(:to_str) { raise ArgumentError, 'boom' }
    end
  end

  # What +backend+ returns for +input+ under +algo+: the stem, or the class
  # of the error it raises.
  def stem_outcome(backend, algo, input)
    backend.public_send(algo, input)
  rescue StandardError => e
    e.class
  end

  def each_stemmer(&)
    {
      'porter' => ->(w) { Classifier::Stemmer.porter(w) },
      'porter2' => ->(w) { Classifier::Stemmer.porter2(w) },
      'pure Ruby porter' => ->(w) { Classifier::Stemmer::PureRuby.porter(w) },
      'pure Ruby porter2' => ->(w) { Classifier::Stemmer::PureRuby.porter2(w) }
    }.each(&)
  end
end
