# rbs_inline: enabled

require 'classifier/stemmer/porter'
require 'classifier/stemmer/porter2'

module Classifier
  # The stemmers that turn words into the terms classifiers count.
  #
  # Two algorithms are built in:
  #
  # - +:porter+, Martin Porter's original algorithm. String#stem and every
  #   classifier use it by default, and it gives the same stems as the
  #   fast-stemmer gem that classifier used before.
  # - +:porter2+, the Snowball English stemmer, a later revision of Porter.
  #   Choose it with <tt>Classifier::Tokenizer::Default.new(stemmer: :porter2)</tt>.
  #   Its stems differ from Porter's, so a model trained with one must be
  #   retrained to use the other.
  #
  # Each returns a new binary (ASCII-8BIT) String: the word's bytes up to the
  # first NUL, stemmed. Only lower-case ASCII letters are stemmed; callers
  # downcase first.
  #
  # The stemmers are C code (ext/classifier_stemmer) with a plain-Ruby copy
  # used when the extension is not compiled. Either way they run only on the
  # main Ractor, like the fast-stemmer extension did.
  module Stemmer
    ALGORITHMS = %i[porter porter2].freeze #: Array[Symbol]

    # Raises Ractor::UnsafeError outside the main Ractor, as the C extension
    # does, so a parallel batch works the same with either one.
    module PureRuby
      class << self
        # @rbs (String) -> String
        def porter(word)
          check_ractor
          Porter.stem(string(word))
        end

        # @rbs (String) -> String
        def porter2(word)
          check_ractor
          Porter2.stem(string(word))
        end

        private

        # The word as a String, converted as the C extension converts it.
        # @rbs (untyped) -> String
        def string(word)
          String.try_convert(word) or raise TypeError, "no implicit conversion of #{word.class} into String"
        end

        # @rbs () -> void
        def check_ractor
          return if !defined?(::Ractor) || ::Ractor.current == ::Ractor.main

          raise ::Ractor::UnsafeError, 'Classifier::Stemmer runs only on the main Ractor'
        end
      end
    end

    # The C extension when it loads, otherwise the pure-Ruby code.
    # CLASSIFIER_PURE_RUBY_STEMMER=true picks the pure-Ruby code, as
    # NATIVE_VECTOR=true does for the LSI backend.
    IMPLEMENTATION = begin
      raise LoadError if ENV['CLASSIFIER_PURE_RUBY_STEMMER'] == 'true'

      require 'classifier/stemmer_ext'
      Native
    rescue LoadError
      PureRuby
    end #: untyped

    BACKEND = IMPLEMENTATION.equal?(PureRuby) ? :ruby : :native #: Symbol

    class << self
      # Stems +word+ with Martin Porter's algorithm.
      # @rbs (String) -> String
      def porter(word) = IMPLEMENTATION.porter(word)

      # Stems +word+ with Porter2, the Snowball English stemmer.
      # @rbs (String) -> String
      def porter2(word) = IMPLEMENTATION.porter2(word)

      # Stems +word+ with +algorithm+, one of ALGORITHMS.
      # @rbs (String, ?Symbol) -> String
      def stem(word, algorithm = :porter)
        case algorithm
        when :porter then IMPLEMENTATION.porter(word)
        when :porter2 then IMPLEMENTATION.porter2(word)
        else raise ArgumentError, "unknown stemmer #{algorithm.inspect}, expected one of #{ALGORITHMS.inspect}"
        end
      end

      # :native when the C extension is loaded, :ruby otherwise.
      # @rbs () -> Symbol
      def backend = BACKEND
    end
  end
end
