# rbs_inline: enabled

module Classifier
  module Contracts
    # Runtime contracts for LSI index builds, item mutations, incremental SVD
    # updates/fallbacks, and proximity ordering. Active only when CLASSIFIER_TRUSTMARK=1.
    class LSIChecker
      extend Trustmark

      # @rbs (Hash[Symbol, untyped]) -> bool
      def self.index_build_valid?(state)
        new.index_build_valid?(state)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.item_transition_valid?(before, after)
        new.item_transition_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.incremental_update_valid?(before, after)
        new.incremental_update_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def self.proximity_valid?(state)
        new.proximity_valid?(state)
      end

      contract do
        inputs state: Hash
        returns Hash
        requires { |state| state.is_a?(Hash) && state.frozen? }
        ensures { |_state, result| LSIChecker.index_build_valid?(result) }
      end
      # @rbs (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_index_build(state)
        state
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && LSIChecker.item_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_item_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && LSIChecker.incremental_update_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_incremental_update(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs state: Hash
        returns Hash
        requires { |state| state.is_a?(Hash) && state.frozen? }
        ensures { |_state, result| LSIChecker.proximity_valid?(result) }
      end
      # @rbs (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_proximity(state)
        state
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def index_build_valid?(state)
        return false unless state[:built_at_version] == state[:version] && state[:needs_rebuild] == false
        return false unless singular_values_valid?(state[:singular_values], state[:vocab_size], state[:item_count])

        dimensions_valid?(state)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def item_transition_valid?(before, after)
        case before[:action]
        when :add then add_transition_valid?(before, after)
        when :remove then remove_transition_valid?(before, after)
        else false
        end
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def incremental_update_valid?(before, after)
        return after[:incremental_enabled] == false && after[:u_rows].nil? && after[:u_cols].nil? if after[:fell_back]
        return false unless incremental_monotonic_and_shaped?(before, after)
        return false unless singular_values_valid?(after[:singular_values], after[:vocab_size], after[:item_count])

        vectors_valid?(after[:vector_sizes], after[:vectors_finite], after[:u_cols], after[:item_count])
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def proximity_valid?(state)
        results = state[:results]
        return false unless results.is_a?(Array)
        return results.empty? if state[:needs_rebuild]
        return false unless results.size == state[:item_count]
        return false unless results.all? { |pair| pair.is_a?(Array) && pair.size == 2 && finite_number?(pair[1]) }

        results.each_cons(2).all? { |left, right| left[1] >= right[1] }
      end

      private

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def incremental_monotonic_and_shaped?(before, after)
        after[:vocab_size] >= before[:vocab_size] &&
          after[:item_count] >= before[:item_count] &&
          after[:version] >= before[:version] &&
          after[:built_at_version] == after[:version] &&
          after[:u_rows] == after[:vocab_size] &&
          after[:u_cols] == after[:singular_values].size &&
          after[:u_cols] <= after[:max_rank] &&
          (before[:u_cols].nil? || after[:u_cols] <= before[:u_cols] + 1)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def add_transition_valid?(before, after)
        expected_size = before[:had_item] ? before[:item_count] : before[:item_count] + 1
        after[:has_item] == true &&
          after[:item_count] == expected_size &&
          after[:version] == before[:version] + 1 &&
          after[:dirty] == true
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def remove_transition_valid?(before, after)
        if before[:had_item]
          after[:has_item] == false &&
            after[:item_count] == before[:item_count] - 1 &&
            after[:version] == before[:version] + 1 &&
            after[:dirty] == true
        else
          after[:has_item] == false &&
            after[:item_count] == before[:item_count] &&
            after[:version] == before[:version] &&
            after[:dirty] == before[:dirty]
        end
      end

      # @rbs (untyped, Integer, Integer) -> bool
      def singular_values_valid?(values, vocab_size, item_count)
        return true if values.nil?
        return false unless values.is_a?(Array)
        return false unless values.size <= [vocab_size, item_count].min
        return false unless values.all? { |value| finite_number?(value) && value >= 0.0 }

        values.each_cons(2).all? { |left, right| left >= right - 1e-12 }
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def dimensions_valid?(state)
        if state[:projection_rows]
          state[:projection_cols] == state[:item_count] &&
            state[:postings_size] == state[:vocab_size] &&
            vectors_valid?(state[:vector_sizes], state[:vectors_finite], state[:projection_rows], state[:item_count])
        elsif state[:u_rows]
          state[:u_rows] == state[:vocab_size] &&
            state[:u_cols] == state[:singular_values].size &&
            vectors_valid?(state[:vector_sizes], state[:vectors_finite], state[:u_cols], state[:item_count])
        elsif state[:item_count] > 1
          vectors_valid?(state[:vector_sizes], state[:vectors_finite], state[:vocab_size], state[:item_count])
        else
          true
        end
      end

      # @rbs (Array[Integer?], bool, Integer, Integer) -> bool
      def vectors_valid?(vector_sizes, vectors_finite, expected_dim, item_count)
        return false unless vectors_finite == true && vector_sizes.size == item_count

        vector_sizes.all? { |size| size == expected_dim }
      end

      # @rbs (untyped) -> bool
      def finite_number?(value)
        value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
      end
    end
  end
end
