# rbs_inline: enabled

require_relative '../contracts'

module Classifier
  class KNN
    # Pure scalar integer helpers for KNN neighbor limits and in-flight change tracking,
    # verified with Z3. Kept in a dedicated file so `trustmark verify` checks an exact
    # proof inventory.
    module NeighborMath
      extend Trustmark

      private

      # Trustmark's Z3 subset models explicit comparisons, not Ruby min/max predicates.
      # rubocop:disable Style/ComparableBetween, Style/MinMaxComparison, Style/NumericPredicate

      # Number of neighbors returned when selecting up to k from available_count candidates.
      contract do
        inputs available_count: Integer, k: Integer
        returns Integer
        requires { |available_count, k| available_count >= 0 && k >= 1 }
        ensures do |available_count, k, result|
          result >= 0 && result <= available_count && result <= k &&
            (available_count == 0 || result >= 1) &&
            ((available_count <= k && result == available_count) ||
             (available_count > k && result == k))
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def neighbor_result_limit(available_count, k) # rubocop:disable Naming/MethodParameterName
        if available_count <= k
          available_count
        else
          k
        end
      end

      # Saturating decrement for @changes_in_flight: never drops below zero.
      contract do
        inputs current: Integer
        returns Integer
        ensures { |_current, result| result >= 0 }
        ensures { |current, result| (current > 0 && result == current - 1) || (current <= 0 && result == 0) }
        pure
      end
      # @rbs (Integer) -> Integer
      def release_in_flight_count(current)
        if current > 0
          current - 1
        else
          0
        end
      end

      # rubocop:enable Style/ComparableBetween, Style/MinMaxComparison, Style/NumericPredicate
    end
  end
end
