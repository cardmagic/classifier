# rbs_inline: enabled

module Classifier
  module Contracts
    # Runtime transition contracts for Bayes training, batch training,
    # untraining, category mutations, and packed-cache invalidation.
    # Active only when CLASSIFIER_TRUSTMARK=1.
    class BayesTransitionChecker
      extend Trustmark

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.train_transition_valid?(before, after)
        new.train_transition_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.untrain_transition_valid?(before, after)
        new.untrain_transition_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.category_transition_valid?(before, after)
        new.category_transition_valid?(before, after)
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && BayesTransitionChecker.train_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_train_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && BayesTransitionChecker.untrain_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_untrain_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && BayesTransitionChecker.category_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_category_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def train_transition_valid?(before, after)
        docs_added = before[:docs_added]
        words_added = before[:words_added]
        return false unless docs_added.is_a?(Integer) && docs_added >= 0
        return false unless words_added.is_a?(Integer) && words_added >= 0
        return false unless after[:category_docs] == before[:category_docs] + docs_added
        return false unless after[:category_words] == before[:category_words] + words_added
        return false unless after[:total_words] == before[:total_words] + words_added
        return false unless train_dirty_and_cache_valid?(before, after, docs_added)

        Checker.bayes_counts_contract?(after[:counts_state], after[:counts_state])
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def untrain_transition_valid?(before, after)
        expected_docs = before[:category_docs].positive? ? before[:category_docs] - 1 : before[:category_docs]
        removed = before[:category_words] - after[:category_words]
        return false unless after[:category_docs] == expected_docs
        return false unless removed.is_a?(Integer) && removed >= 0 && removed <= before[:requested_words]
        return false unless after[:total_words] == before[:total_words] - removed
        return false unless after[:dirty] == true && after[:caches_invalidated] == true && after[:zero_words_pruned] == true

        Checker.bayes_counts_contract?(after[:counts_state], after[:counts_state])
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def category_transition_valid?(before, after)
        valid = case before[:action]
                when :add then add_category_valid?(before, after)
                when :remove then remove_category_valid?(before, after)
                else false
                end
        valid && Checker.bayes_counts_contract?(after[:counts_state], after[:counts_state])
      end

      private

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped], Integer) -> bool
      def train_dirty_and_cache_valid?(before, after, docs_added)
        return after[:dirty] == before[:dirty] if docs_added.zero?

        after[:dirty] == true && after[:caches_invalidated] == true
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def add_category_valid?(before, after)
        return false unless after[:packed_disabled] == true && after[:categories].include?(before[:category])
        return false unless after[:total_words] == before[:total_words]

        if before[:existed]
          after[:categories] == before[:categories] && after[:dirty] == before[:dirty]
        else
          after[:categories].size == before[:categories].size + 1 &&
            after[:dirty] == true &&
            after[:caches_invalidated] == true
        end
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def remove_category_valid?(before, after)
        !after[:categories].include?(before[:category]) &&
          after[:categories].size == before[:categories].size - 1 &&
          after[:total_words] == before[:total_words] - before[:removed_category_words] &&
          after[:deleted_word_count].to_i == before[:removed_category_words] &&
          after[:dirty] == true &&
          after[:caches_invalidated] == true
      end
    end
  end
end
