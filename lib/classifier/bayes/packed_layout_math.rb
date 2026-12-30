# rbs_inline: enabled

require_relative '../contracts'

module Classifier
  class Bayes
    # Pure scalar integer layout helpers for PackedInference, verified with Z3.
    # Kept in a dedicated file so `trustmark verify` checks an exact proof inventory.
    module PackedLayoutMath
      extend Trustmark

      private

      # Trustmark's Z3 subset models explicit comparisons and single-level if/else expressions.
      # rubocop:disable Style/ComparableBetween, Style/MinMaxComparison

      # Ensures category_count is at least 1 before capping to ROW_WIDTH.
      contract do
        inputs category_count: Integer
        returns Integer
        ensures { |_category_count, result| result >= 1 }
        ensures do |category_count, result|
          (category_count < 1 && result == 1) || (category_count >= 1 && result == category_count)
        end
        pure
      end
      # @rbs (Integer) -> Integer
      def positive_row_width(category_count)
        if category_count < 1
          1
        else
          category_count
        end
      end

      # Caps a positive category count at ROW_WIDTH (ROW_WIDTH = 8).
      contract do
        inputs category_count: Integer
        returns Integer
        requires { |category_count| category_count >= 1 }
        ensures { |_category_count, result| result >= 1 && result <= 8 }
        ensures do |category_count, result|
          (category_count <= 8 && result == category_count) || (category_count > 8 && result == 8)
        end
        pure
      end
      # @rbs (Integer) -> Integer
      def packed_row_width(category_count)
        if category_count <= 8
          category_count
        else
          8
        end
      end

      # rubocop:enable Style/ComparableBetween, Style/MinMaxComparison

      # Total packed row slots needed for vocab_size known words plus the
      # unknown-word sentinel row.
      contract do
        inputs vocab_size: Integer, span: Integer
        returns Integer
        requires { |vocab_size, span| vocab_size >= 0 && span >= 1 }
        ensures { |vocab_size, span, result| result == (vocab_size + 1) * span }
        ensures { |vocab_size, span, result| result >= span && result > vocab_size * span }
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def packed_row_capacity(vocab_size, span)
        (vocab_size + 1) * span
      end

      # Trailing zero-padding entries needed to fill the last packed row slice.
      contract do
        inputs category_count: Integer, width: Integer, span: Integer
        returns Integer
        requires do |category_count, width, span|
          category_count >= 0 && width >= 1 && span >= 1 && width * span >= category_count
        end
        ensures { |category_count, width, span, result| result >= 0 && category_count + result == width * span }
        pure
      end
      # @rbs (Integer, Integer, Integer) -> Integer
      def packed_padding_count(category_count, width, span)
        (width * span) - category_count
      end
    end
  end
end
