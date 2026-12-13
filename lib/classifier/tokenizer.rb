# rbs_inline: enabled

require 'json'

module Classifier
  # The interface for pluggable tokenizers. A tokenizer turns text into
  # terms; the classifier counts them.
  #
  #   class JapaneseTokenizer
  #     include Classifier::Tokenizer
  #     def tokenize(text) = TinySegmenter.new.segment(text)
  #   end
  #
  #   Classifier::Bayes.new(:news, :sports, tokenizer: JapaneseTokenizer.new)
  #
  # Pass an instance as the +tokenizer:+ option of Bayes, LSI, TFIDF,
  # LogisticRegression, or KNN. A custom tokenizer replaces the whole
  # built-in pipeline, so stemming, stop words, lowercasing, and
  # +min_word_length+ are its job. Including this module lets a model save
  # the tokenizer: JSON stores the class name and #config, and loading
  # rebuilds it with +from_config+.
  module Tokenizer
    # Class methods added to classes that include Classifier::Tokenizer.
    module ClassMethods
      # Rebuilds a tokenizer from the settings its #config returned.
      # The default calls +new+ with those settings as keyword arguments.
      # @rbs (Hash[String, untyped]) -> Tokenizer
      def from_config(config)
        new(**config.transform_keys(&:to_sym)) # steep:ignore
      end
    end

    # @rbs (Module) -> void
    def self.included(base)
      super
      base.extend(ClassMethods)
    end

    # Returns the terms of +text+, in order, repeats included.
    # Terms are Strings; empty ones are dropped by the classifier.
    # @rbs (String) -> Array[String]
    def tokenize(text)
      raise NotImplementedError, "#{self.class} must implement tokenize(text)"
    end

    # JSON-safe settings (nil, true, false, numbers, strings, and arrays and
    # hashes of those) needed to rebuild this tokenizer with +from_config+.
    # @rbs () -> Hash[String | Symbol, untyped]
    def config
      {}
    end

    CONST_NAME = /\A[A-Z]\w*(?:::[A-Z]\w*)*\z/ #: Regexp
    private_constant :CONST_NAME

    class << self
      # Checks the +tokenizer:+ option of a classifier. nil means the
      # built-in default path.
      # @rbs (untyped) -> untyped
      def validate!(tokenizer)
        return nil if tokenizer.nil?
        return tokenizer if tokenizer.respond_to?(:tokenize)

        raise ArgumentError,
              "tokenizer must respond to tokenize(text), got #{tokenizer.class}. " \
              'Pass an object of a class that includes Classifier::Tokenizer and defines tokenize; ' \
              'lambdas are not supported because they cannot be saved.'
      end

      # Counts the terms of +text+ in first-occurrence order.
      # @rbs (untyped, String) -> Hash[Symbol, Integer]
      def term_counts(tokenizer, text)
        counts = Hash.new(0) #: Hash[Symbol, Integer]
        tokenizer.tokenize(text).each do |term|
          term = term.to_s
          counts[term.to_sym] += 1 unless term.empty?
        end
        counts
      end

      # The JSON form of +tokenizer+: its class name and config.
      # Raises TokenizerError if it cannot be rebuilt from that.
      # @rbs (untyped) -> Hash[String, untyped]
      def dump(tokenizer)
        name = tokenizer.class.name
        unless tokenizer.is_a?(Tokenizer)
          raise TokenizerError, "Cannot save tokenizer #{name || tokenizer.class.inspect}: " \
                                'its class does not include Classifier::Tokenizer'
        end
        raise TokenizerError, 'Cannot save a tokenizer of an anonymous class' unless name

        config = tokenizer.config
        path = {} #: Hash[untyped, bool]
        unless config.is_a?(Hash) && json_safe?(config, path.compare_by_identity)
          raise TokenizerError, "Cannot save tokenizer #{name}: config must be a Hash of JSON-safe values " \
                                '(nil, true, false, numbers, strings, arrays, hashes)'
        end
        { 'class' => name, 'config' => JSON.parse(JSON.generate(config)) }
      end

      # Rebuilds a tokenizer saved by #dump. Only classes that are already
      # loaded and include Classifier::Tokenizer are accepted.
      # @rbs (untyped) -> Tokenizer?
      def load(data)
        return nil if data.nil?
        raise TokenizerError, 'Saved tokenizer must be an object with a "class" name' unless data.is_a?(Hash)

        name = data['class']
        config = data['config'] || {}
        unless name.is_a?(String) && name.match?(CONST_NAME)
          raise TokenizerError, "Saved tokenizer has an invalid class name: #{name.inspect}"
        end
        raise TokenizerError, "Saved tokenizer #{name} has a config that is not a Hash" unless config.is_a?(Hash)

        tokenizer_class(name).from_config(config)
      end

      private

      # @rbs (String) -> untyped
      def tokenizer_class(name)
        klass = name.split('::').reduce(Object) do |scope, part|
          unless scope.is_a?(Module) && scope.const_defined?(part, false) && !scope.autoload?(part)
            raise TokenizerError, "Saved model needs tokenizer #{name}; require it before loading"
          end

          scope.const_get(part, false)
        end
        return klass if klass.is_a?(Class) && klass.include?(Tokenizer)

        raise TokenizerError, "Saved tokenizer #{name} does not include Classifier::Tokenizer"
      end

      # +path+ holds the arrays and hashes being checked, so a config that
      # contains itself is rejected instead of recursing forever.
      # @rbs (untyped, Hash[untyped, bool]) -> bool
      def json_safe?(value, path)
        case value
        when nil, true, false, String, Integer then true
        when Float then value.finite?
        when Array, Hash then json_safe_container?(value, path)
        else false
        end
      end

      # @rbs (Array[untyped] | Hash[untyped, untyped], Hash[untyped, bool]) -> bool
      def json_safe_container?(value, path)
        return false if path.key?(value)

        path[value] = true
        safe =
          if value.is_a?(Hash)
            value.all? { |key, item| (key.is_a?(String) || key.is_a?(Symbol)) && json_safe?(item, path) }
          else
            value.all? { |item| json_safe?(item, path) }
          end
        path.delete(value)
        safe
      end
    end

    # Today's built-in pipeline as an object: strip punctuation, split on
    # whitespace, lowercase, drop stop words and short words, and stem.
    #
    # +symbols: true+ also keeps runs of non-word characters, as
    # String#word_hash does (Bayes and LogisticRegression); +symbols: false+
    # matches String#clean_word_hash (LSI and TFIDF). +stopwords: false+
    # keeps stop words, so "New York" can become one n-gram.
    #
    # +stemmer:+ picks the stemmer: +:porter+ (the default, Martin Porter's
    # algorithm, the one String#stem uses) or +:porter2+ (the Snowball
    # English stemmer). The two give different terms, so a model trained
    # with one must be retrained to use the other.
    class Default
      include Tokenizer

      attr_reader :min_word_length #: Integer
      attr_reader :symbols #: bool
      attr_reader :stopwords #: bool
      attr_reader :stemmer #: Symbol

      # @rbs (?min_word_length: Integer, ?symbols: bool, ?stopwords: bool, ?stemmer: Symbol | String) -> void
      def initialize(min_word_length: Classifier.config.min_word_length, symbols: false, stopwords: true,
                     stemmer: :porter)
        raise ArgumentError, 'min_word_length must be an Integer' unless min_word_length.is_a?(Integer)

        @min_word_length = min_word_length
        @symbols = symbols ? true : false
        @stopwords = stopwords ? true : false
        @stemmer = Default.stemmer_name(stemmer)
        freeze
      end

      # The stemmer option as a Symbol, from a Symbol or (as saved JSON has
      # it) a String. Raises ArgumentError for an unknown stemmer.
      # @rbs (untyped) -> Symbol
      def self.stemmer_name(stemmer)
        name = stemmer.is_a?(String) ? stemmer.to_sym : stemmer
        return name if Stemmer::ALGORITHMS.include?(name)

        raise ArgumentError, "stemmer must be one of #{Stemmer::ALGORITHMS.inspect}, got #{stemmer.inspect}"
      end

      # @rbs (String) -> Array[String]
      def tokenize(text)
        terms = [] #: Array[String]
        text.gsub(/[^\w\s]/, '').split.each do |word|
          word = word.downcase
          next if @stopwords && String::CORPUS_SKIP_WORDS.include?(word)
          next if word.length < @min_word_length

          terms << (@stemmer == :porter ? word.stem : Stemmer.porter2(word))
        end
        terms.concat(text.gsub(/\w/, ' ').split) if @symbols
        terms
      end

      # The stemmer is saved only when it is not the default, so a model
      # saved with the default tokenizer reads the same as before.
      # @rbs () -> Hash[String, untyped]
      def config
        config = { 'min_word_length' => @min_word_length, 'symbols' => @symbols, 'stopwords' => @stopwords } #: Hash[String, untyped]
        config['stemmer'] = @stemmer.to_s unless @stemmer == :porter
        config
      end

      # @rbs () -> Hash[String, untyped]
      def marshal_dump
        config
      end

      # @rbs (Hash[String, untyped]) -> void
      def marshal_load(config)
        initialize(**config.transform_keys(&:to_sym))
      end
    end

    # Word n-grams over a base tokenizer. With +range: [1, 2]+, "new york
    # times" gives the terms of the base tokenizer followed by its adjacent
    # pairs joined with "_" (the joiner TFIDF's +ngram_range+ uses).
    class NGram
      include Tokenizer

      attr_reader :range #: Array[Integer]
      attr_reader :base #: untyped

      # @rbs (?range: Array[Integer], ?base: untyped) -> void
      def initialize(range: [1, 2], base: Default.new)
        unless range.is_a?(Array) && range.size == 2 && range.all?(Integer) && range[0].positive? && range[0] <= range[1]
          raise ArgumentError, 'range must be [min, max] with 1 <= min <= max'
        end

        raise ArgumentError, 'base must be a tokenizer, not nil' if base.nil?

        @range = range.dup.freeze
        @base = Tokenizer.validate!(base)
        freeze
      end

      # @rbs (String) -> Array[String]
      def tokenize(text)
        words = @base.tokenize(text).map(&:to_s).reject(&:empty?)
        terms = [] #: Array[String]
        (@range[0]..@range[1]).each do |n|
          words.each_cons(n) { |gram| terms << gram.join('_') }
        end
        terms
      end

      # @rbs () -> Hash[String, untyped]
      def config
        { 'range' => @range.dup, 'base' => Tokenizer.dump(@base) }
      end

      # @rbs (Hash[String, untyped]) -> NGram
      def self.from_config(config)
        base = config['base'] ? Tokenizer.load(config['base']) : Default.new
        new(range: config.fetch('range', [1, 2]), base: base)
      end

      # @rbs () -> Array[untyped]
      def marshal_dump
        [@range, @base]
      end

      # @rbs (Array[untyped]) -> void
      def marshal_load(data)
        initialize(range: data[0], base: data[1])
      end
    end
  end
end
