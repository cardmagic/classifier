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

      # Trustmark's Z3 subset models explicit comparisons and nested if/else expressions.
      # rubocop:disable Style/IfInsideElse, Style/ComparableBetween, Style/MinMaxComparison, Style/NumericPredicate, Metrics/PerceivedComplexity

      # Maximum possible SVD rank for a term_count x doc_count matrix.
      contract do
        inputs term_count: Integer, doc_count: Integer
        returns Integer
        requires { |term_count, doc_count| term_count >= 0 && doc_count >= 0 }
        ensures do |term_count, doc_count, result|
          result >= 0 && result <= term_count && result <= doc_count &&
            ((term_count <= doc_count && result == term_count) ||
             (term_count > doc_count && result == doc_count))
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def max_svd_rank(term_count, doc_count)
        if term_count <= doc_count
          term_count
        else
          doc_count
        end
      end

      # Maps a rounded cutoff count onto a valid 0-based singular value index.
      contract do
        inputs rounded_count: Integer, total_values: Integer
        returns Integer
        requires { |rounded_count, total_values| rounded_count >= 0 && total_values >= 1 }
        ensures { |_rounded_count, total_values, result| result >= 0 && result < total_values }
        ensures do |rounded_count, total_values, result|
          (rounded_count <= 1 && result == 0) ||
            (rounded_count >= total_values && result == total_values - 1) ||
            (rounded_count > 1 && rounded_count < total_values && result == rounded_count - 1)
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def bounded_cutoff_index(rounded_count, total_values)
        if rounded_count <= 1
          0
        else
          if rounded_count >= total_values
            total_values - 1
          else
            rounded_count - 1
          end
        end
      end

      # Effective number of nearest neighbors allowed to vote under the :nearest rule.
      # A rounded window of 0 falls back to item_count; result is always in
      # [1, min(effective_window, item_count, vote_neighbors)].
      contract do
        inputs rounded_window: Integer, item_count: Integer, vote_neighbors: Integer
        returns Integer
        requires { |rounded_window, item_count, vote_neighbors| rounded_window >= 0 && item_count >= 1 && vote_neighbors >= 1 }
        ensures { |_rounded_window, item_count, vote_neighbors, result| result >= 1 && result <= item_count && result <= vote_neighbors }
        ensures { |rounded_window, _item_count, _vote_neighbors, result| rounded_window == 0 || result <= rounded_window }
        ensures do |rounded_window, item_count, vote_neighbors, result|
          (rounded_window == 0 && (result == item_count || result == vote_neighbors)) ||
            (rounded_window > 0 && (result == rounded_window || result == item_count || result == vote_neighbors))
        end
        pure
      end
      # @rbs (Integer, Integer, Integer) -> Integer
      def nearest_vote_limit(rounded_window, item_count, vote_neighbors)
        if rounded_window <= 0
          if item_count <= vote_neighbors
            item_count
          else
            vote_neighbors
          end
        else
          if rounded_window <= item_count
            if rounded_window <= vote_neighbors
              rounded_window
            else
              vote_neighbors
            end
          else
            if item_count <= vote_neighbors
              item_count
            else
              vote_neighbors
            end
          end
        end
      end

      # Bounds incremental SVD rank to max_rank without exceeding current_rank.
      contract do
        inputs current_rank: Integer, max_rank: Integer
        returns Integer
        requires { |current_rank, max_rank| current_rank >= 0 && max_rank >= 1 }
        ensures do |current_rank, max_rank, result|
          result >= 0 && result <= current_rank && result <= max_rank &&
            ((current_rank <= max_rank && result == current_rank) ||
             (current_rank > max_rank && result == max_rank))
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def truncated_rank(current_rank, max_rank)
        if current_rank <= max_rank
          current_rank
        else
          max_rank
        end
      end

      # rubocop:enable Style/IfInsideElse, Style/ComparableBetween, Style/MinMaxComparison, Style/NumericPredicate, Metrics/PerceivedComplexity
    end
  end
end
