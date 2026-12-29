# rbs_inline: enabled

module Classifier
  module Contracts
    # Runtime contracts for LogisticRegression training, category, fitting, and
    # label-selection boundaries. Active only when CLASSIFIER_TRUSTMARK=1.
    class LogisticRegressionChecker
      extend Trustmark

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.train_transition_valid?(before, after)
        new.train_transition_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.add_category_transition_valid?(before, after)
        new.add_category_transition_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.fit_transition_valid?(before, after)
        new.fit_transition_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def self.classify_result_valid?(state)
        new.classify_result_valid?(state)
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && LogisticRegressionChecker.train_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_train_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && LogisticRegressionChecker.add_category_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_add_category_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && LogisticRegressionChecker.fit_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_fit_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs state: Hash
        returns Hash
        requires { |state| state.is_a?(Hash) && state.frozen? }
        ensures { |_state, result| LogisticRegressionChecker.classify_result_valid?(result) }
      end
      # @rbs (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_classify_result(state)
        state
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def train_transition_valid?(before, after)
        added = before[:added_docs]
        return false unless added.is_a?(Integer) && added >= 0
        return false unless after[:categories] == before[:categories]
        return false unless after[:training_data_size] == before[:training_data_size] + added
        return false unless before[:added_words].all? { |word| after[:vocabulary_keys].include?(word) }

        !added.positive? || (after[:fitted] == false && after[:dirty] == true)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def add_category_transition_valid?(before, after)
        if before[:existed]
          return after[:categories] == before[:categories] &&
                 after[:fitted] == before[:fitted] &&
                 after[:dirty] == before[:dirty]
        end

        after[:categories] == before[:categories] + [before[:category]] &&
          after[:new_weights].is_a?(Hash) &&
          after[:new_weights].empty? &&
          after[:new_bias] == 0.0 &&
          after[:fitted] == false &&
          after[:dirty] == true
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def fit_transition_valid?(before, after)
        if before[:training_data_size].zero?
          return after[:fitted] == before[:fitted] &&
                 after[:dirty] == before[:dirty] &&
                 after[:training_data_size].zero?
        end

        return false unless after[:fitted] == true && after[:dirty] == true && after[:training_data_size].zero?
        return false unless after[:categories].size >= 2

        dimensions_and_values_valid?(after)
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def classify_result_valid?(state)
        probabilities = state[:probabilities]
        label = state[:label]
        prob_state = { categories: state[:categories], probabilities: probabilities }
        return false unless Checker.logistic_probabilities_contract?(prob_state, prob_state)
        return false unless label.is_a?(String) && probabilities.key?(label)

        best_key, best_value = probabilities.max_by { |_, value| value }
        best_key == label && probabilities[label] == best_value
      end

      private

      # @rbs (Hash[Symbol, untyped]) -> bool
      def dimensions_and_values_valid?(after)
        unique_categories = after[:categories].uniq.sort
        weights = after[:weights]
        bias = after[:bias]
        vocab_keys = after[:vocabulary_keys]
        return false unless weights.keys.sort == unique_categories && bias.keys.sort == unique_categories
        return false unless bias.values.all? { |value| finite_number?(value) }

        weights.values.all? do |cat_weights|
          cat_weights.is_a?(Hash) &&
            vocab_keys.all? { |word| cat_weights.key?(word) } &&
            cat_weights.values.all? { |value| finite_number?(value) }
        end
      end

      # @rbs (untyped) -> bool
      def finite_number?(value)
        value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
      end
    end
  end
end
