# rbs_inline: enabled

require_relative '../contracts'

module Classifier
  class TFIDF
    # Pure scalar integer helpers for TF-IDF n-gram windowing, verified with Z3.
    # Kept in a dedicated file so `trustmark verify` checks an exact proof inventory.
    module TermMath
      extend Trustmark

      private

      # Trustmark's Z3 subset models explicit comparisons, not Ruby predicates.
      # rubocop:disable Style/ComparableBetween, Style/NumericPredicate

      # Number of contiguous n-grams of length ngram_size in a sequence of token_count tokens.
      contract do
        inputs token_count: Integer, ngram_size: Integer
        returns Integer
        requires { |token_count, ngram_size| token_count >= 0 && ngram_size >= 1 }
        ensures { |token_count, _ngram_size, result| result >= 0 && result <= token_count }
        ensures do |token_count, ngram_size, result|
          (token_count < ngram_size && result == 0) ||
            (token_count >= ngram_size && result >= 1 && result + ngram_size - 1 == token_count)
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def ngram_window_count(token_count, ngram_size)
        if token_count < ngram_size
          0
        else
          token_count - ngram_size + 1
        end
      end

      # rubocop:enable Style/ComparableBetween, Style/NumericPredicate
    end
  end
end
