# rbs_inline: enabled

require_relative '../contracts'

module Classifier
  class LSI
    # Pure scalar integer rank and index-bound helpers for LSI and IncrementalSVD,
    # verified with Z3. Kept in a dedicated file so `trustmark verify` checks an
    # exact proof inventory.
    module IndexMath
      extend Trustmark

      private

      # Trustmark's Z3 subset models explicit comparisons and single-level if/else expressions.
      # rubocop:disable Style/ComparableBetween, Style/MinMaxComparison, Style/NumericPredicate

      # Maximum possible SVD rank for a term_count x doc_count matrix.
      contract do
        inputs term_count: Integer, doc_count: Integer
        returns Integer
        requires { |term_count, doc_count| term_count >= 0 && doc_count >= 0 }
        ensures { |term_count, doc_count, result| result >= 0 && result <= term_count && result <= doc_count }
        ensures do |term_count, doc_count, result|
          (term_count <= doc_count && result == term_count) || (term_count > doc_count && result == doc_count)
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def max_svd_rank(term_count, doc_count)
        term_count <= doc_count ? term_count : doc_count
      end

      # Ensures a rounded cutoff count retains at least one singular value.
      contract do
        inputs rounded_count: Integer
        returns Integer
        requires { |rounded_count| rounded_count >= 0 }
        ensures { |_rounded_count, result| result >= 1 }
        ensures { |rounded_count, result| (rounded_count <= 1 && result == 1) || (rounded_count > 1 && result == rounded_count) }
        pure
      end
      # @rbs (Integer) -> Integer
      def positive_cutoff_count(rounded_count)
        rounded_count <= 1 ? 1 : rounded_count
      end

      # Maps a positive kept-value count onto a valid 0-based singular value index.
      contract do
        inputs kept_count: Integer, total_values: Integer
        returns Integer
        requires { |kept_count, total_values| kept_count >= 1 && total_values >= 1 }
        ensures { |_kept_count, total_values, result| result >= 0 && result < total_values }
        ensures do |kept_count, total_values, result|
          (kept_count >= total_values && result == total_values - 1) || (kept_count < total_values && result == kept_count - 1)
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def bounded_cutoff_index(kept_count, total_values)
        kept_count >= total_values ? total_values - 1 : kept_count - 1
      end

      # Maps a zero rounded cutoff window onto item_count so at least one neighbor votes.
      contract do
        inputs rounded_window: Integer, item_count: Integer
        returns Integer
        requires { |rounded_window, item_count| rounded_window >= 0 && item_count >= 1 }
        ensures { |_rounded_window, _item_count, result| result >= 1 }
        ensures do |rounded_window, item_count, result|
          (rounded_window == 0 && result == item_count) || (rounded_window > 0 && result == rounded_window)
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def effective_vote_window(rounded_window, item_count)
        rounded_window <= 0 ? item_count : rounded_window
      end

      # Bounds a positive vote count candidate by a positive upper bound.
      contract do
        inputs candidate: Integer, upper_bound: Integer
        returns Integer
        requires { |candidate, upper_bound| candidate >= 1 && upper_bound >= 1 }
        ensures { |candidate, upper_bound, result| result >= 1 && result <= candidate && result <= upper_bound }
        ensures do |candidate, upper_bound, result|
          (candidate <= upper_bound && result == candidate) || (candidate > upper_bound && result == upper_bound)
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def bounded_vote_limit(candidate, upper_bound)
        candidate <= upper_bound ? candidate : upper_bound
      end

      # Bounds incremental SVD rank to max_rank without exceeding current_rank.
      contract do
        inputs current_rank: Integer, max_rank: Integer
        returns Integer
        requires { |current_rank, max_rank| current_rank >= 0 && max_rank >= 1 }
        ensures { |current_rank, max_rank, result| result >= 0 && result <= current_rank && result <= max_rank }
        ensures do |current_rank, max_rank, result|
          (current_rank <= max_rank && result == current_rank) || (current_rank > max_rank && result == max_rank)
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def truncated_rank(current_rank, max_rank)
        current_rank <= max_rank ? current_rank : max_rank
      end

      # rubocop:enable Style/ComparableBetween, Style/MinMaxComparison, Style/NumericPredicate
    end
  end
end
