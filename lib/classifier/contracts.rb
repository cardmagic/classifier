# rbs_inline: enabled

module Classifier
  # Optional Trustmark integration. Enabled only when CLASSIFIER_TRUSTMARK=1 is
  # present in the environment before Classifier loads; without it neither
  # trustmark nor trustmark-runtime is loaded and #contract is a no-op.
  #
  # In checked mode, only `trustmark/runtime` is required so Prism and the Z3
  # verifier stay out of ordinary runtime and test processes. If the host
  # application already disabled global ::Trustmark checks before loading
  # Classifier, Classifier temporarily enables them while extending its own
  # classes and restores the host setting immediately afterwards.
  module Trustmark
    ENABLED = ENV['CLASSIFIER_TRUSTMARK'] == '1' #: bool
    if ENABLED
      preloaded = defined?(::Trustmark)
      require 'trustmark/runtime'
      ::Trustmark.enable! unless preloaded
    end

    # @rbs () -> bool
    def self.enabled?
      ENABLED
    end

    # @rbs (Module) -> void
    def self.extended(base)
      return unless ENABLED

      if ::Trustmark.enabled?
        base.extend(::Trustmark)
      else
        ::Trustmark.enable!
        begin
          base.extend(::Trustmark)
        ensure
          ::Trustmark.disable!
        end
      end
    end

    private

    # The adapter's no-op contract used when Trustmark is disabled.
    # @rbs () { () [self: ::Trustmark::Contract] -> void } -> nil
    def contract(&)
      nil
    end
  end

  private_constant :Trustmark

  # Runtime contract checker for whole-model count invariants and classifier
  # output scales. The checker is stateless: callers pass a Hash snapshot of
  # the fields to check, and every check returns that Hash unchanged.
  #
  # The class lives outside lib/classifier/bayes.rb because `trustmark verify`
  # requires every contract in a verified file to be provable; the bayes.rb
  # proof inventory is exactly the three scalar document-count helpers.
  module Contracts
    # Runtime predicates and Trustmark contracts for whole-model counts,
    # Bayes log-probability scores, and logistic-regression probabilities and
    # logits. Instantiate with no arguments.
    class Checker
      extend Trustmark

      # @rbs (untyped, untyped) -> bool
      def self.bayes_counts_contract?(state, result)
        new.bayes_counts_contract?(state, result)
      end

      # @rbs (untyped, untyped) -> bool
      def self.bayes_scores_contract?(state, result)
        new.bayes_scores_contract?(state, result)
      end

      # @rbs (untyped, untyped) -> bool
      def self.logistic_logits_contract?(state, result)
        new.logistic_logits_contract?(state, result)
      end

      # @rbs (untyped, untyped) -> bool
      def self.logistic_probabilities_contract?(state, result)
        new.logistic_probabilities_contract?(state, result)
      end

      # Return true when +state+ satisfies the whole-model count invariants.
      # Used before operations to skip the new check on legacy inconsistent
      # models whose old behavior must be preserved.
      # @rbs (untyped) -> bool
      def bayes_counts_valid?(state)
        bayes_counts_contract?(state, state)
      end

      contract do
        inputs state: Hash
        returns Hash
        ensures { |state, result| Contracts::Checker.bayes_counts_contract?(state, result) }
      end
      # @rbs (Hash[untyped, untyped]) -> Hash[untyped, untyped]
      def check_bayes_counts(state)
        state
      end

      contract do
        inputs state: Hash
        returns Hash
        ensures { |state, result| Contracts::Checker.bayes_scores_contract?(state, result) }
      end
      # @rbs (Hash[untyped, untyped]) -> Hash[untyped, untyped]
      def check_bayes_scores(state)
        state
      end

      contract do
        inputs state: Hash
        returns Hash
        ensures { |state, result| Contracts::Checker.logistic_logits_contract?(state, result) }
      end
      # @rbs (Hash[untyped, untyped]) -> Hash[untyped, untyped]
      def check_logistic_logits(state)
        state
      end

      contract do
        inputs state: Hash
        returns Hash
        ensures { |state, result| Contracts::Checker.logistic_probabilities_contract?(state, result) }
      end
      # @rbs (Hash[untyped, untyped]) -> Hash[untyped, untyped]
      def check_logistic_probabilities(state)
        state
      end

      # Whole-model count contract. Checks @categories, @category_counts,
      # @category_word_count, and @total_words in one pass. Missing category
      # entries are treated as zero.
      # @rbs (untyped, untyped) -> bool
      def bayes_counts_contract?(state, result)
        return false unless result.equal?(state) && state.is_a?(Hash)
        return false unless bayes_counts_domain?(state)
        return false unless bayes_words_domain?(state)
        return false unless bayes_category_totals_match?(state)
        return false unless bayes_totals_match?(state)

        true
      end

      # Bayes classifications are log probabilities: one finite nonpositive
      # score per trained category, or exactly -Infinity for a zero-document
      # category. NaN and +Infinity never pass.
      # @rbs (untyped, untyped) -> bool
      def bayes_scores_contract?(state, result)
        return false unless result.equal?(state) && state.is_a?(Hash)

        categories = state_value(state, :categories)
        names = category_names(categories)
        scores = state_value(state, :scores)
        return false unless names && scores.is_a?(Hash)
        return false unless scores.keys.sort == names.sort

        counts = bayes_category_counts(state, names)
        return false unless counts

        names.all? { |name| valid_bayes_score?(scores[name], counts[name]) }
      end

      # LogisticRegression probabilities: one finite value in [0, 1] per
      # category, summing to 1 within 1e-9.
      # @rbs (untyped, untyped) -> bool
      def logistic_probabilities_contract?(state, result)
        return false unless result.equal?(state) && state.is_a?(Hash)

        names = category_names(state_value(state, :categories))
        probabilities = state_value(state, :probabilities)
        return false unless names && probabilities.is_a?(Hash)

        probability_map_valid?(probabilities, names)
      end

      # LogisticRegression classifications are raw logits: one finite value
      # per category, with no sum constraint.
      # @rbs (untyped, untyped) -> bool
      def logistic_logits_contract?(state, result)
        return false unless result.equal?(state) && state.is_a?(Hash)

        names = category_names(state_value(state, :categories))
        logits = state_value(state, :logits)
        return false unless names && logits.is_a?(Hash)

        logits.keys.sort == names.sort && logits.values.all? { |value| finite_number?(value) }
      end

      # @rbs (untyped) -> bool
      def bayes_counts_domain?(state)
        categories = state_value(state, :categories)
        counts = state_value(state, :category_counts)
        return false unless categories.is_a?(Hash) && counts.is_a?(Hash)
        return false unless categories.keys.all?(Symbol)
        return false unless counts.keys.all? { |key| key.is_a?(Symbol) && categories.key?(key) }

        counts.values.all? { |count| nonnegative_integer?(count) }
      end

      # @rbs (untyped) -> bool
      def bayes_words_domain?(state)
        categories = state_value(state, :categories)
        word_totals = state_value(state, :category_word_count)
        return false unless categories.is_a?(Hash) && word_totals.is_a?(Hash)
        return false unless bayes_word_domain_keys?(categories, word_totals)
        return false unless word_totals.values.all? { |count| nonnegative_integer?(count) }
        return false unless nonnegative_integer?(state_value(state, :total_words))

        categories.values.all? { |words| valid_word_hash?(words) }
      end

      # @rbs (Hash[untyped, untyped], Hash[untyped, untyped]) -> bool
      def bayes_word_domain_keys?(categories, word_totals)
        categories.keys.all?(Symbol) &&
          word_totals.keys.all? { |key| key.is_a?(Symbol) && categories.key?(key) }
      end

      # @rbs (untyped) -> bool
      def bayes_category_totals_match?(state)
        categories = state_value(state, :categories)
        word_totals = state_value(state, :category_word_count)
        categories.all? do |category, words|
          (word_totals[category] || 0) == words.values.sum
        end
      end

      # @rbs (untyped) -> bool
      def bayes_totals_match?(state)
        categories = state_value(state, :categories)
        word_totals = state_value(state, :category_word_count)
        total = categories.keys.sum { |category| word_totals[category] || 0 }
        state_value(state, :total_words) == total
      end

      # @rbs (untyped) -> bool
      def valid_word_hash?(words)
        return false unless words.is_a?(Hash)
        return false unless words.keys.all?(Symbol)

        words.values.all? { |count| nonnegative_integer?(count) }
      end

      # @rbs (untyped) -> bool
      def nonnegative_integer?(value)
        value.is_a?(Integer) && value >= 0
      end

      # @rbs (untyped) -> bool
      def finite_number?(value)
        value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
      end

      # @rbs (untyped, Integer) -> bool
      def valid_bayes_score?(score, document_count)
        return score == -Float::INFINITY if document_count.zero?

        finite_nonpositive_score?(score)
      end

      # @rbs (untyped) -> bool
      def finite_nonpositive_score?(score)
        return score <= 0 if score.is_a?(Integer)

        score.is_a?(Float) && score.finite? && score <= 0
      end

      # @rbs (untyped) -> bool
      def probability_value?(value)
        return value.between?(0, 1) if value.is_a?(Integer)

        value.is_a?(Float) && value.finite? && value.between?(0, 1)
      end

      # @rbs (Hash[untyped, untyped], Array[String]) -> bool
      def probability_map_valid?(probabilities, names)
        return false unless probabilities.keys.sort == names.sort
        return false unless probabilities.values.all? { |value| probability_value?(value) }

        (probabilities.values.sum - 1.0).abs <= 1e-9
      end

      # @rbs (untyped) -> Array[String]?
      def category_names(categories)
        return nil unless categories.is_a?(Hash) || categories.is_a?(Array)

        keys = categories.is_a?(Hash) ? categories.keys : categories
        return nil unless keys.all? { |key| key.is_a?(Symbol) || key.is_a?(String) }

        keys.map(&:to_s)
      end

      # @rbs (untyped, Array[String]) -> Hash[String, Integer]?
      def bayes_category_counts(state, names)
        raw = state_value(state, :category_counts)
        raw = state_value(state, :document_counts) unless raw.is_a?(Hash)
        return nil unless raw.is_a?(Hash)

        counts = {} #: Hash[String, Integer]
        names.each do |name|
          value = if raw.key?(name)
                    raw[name]
                  elsif raw.key?(name.to_sym)
                    raw[name.to_sym]
                  else
                    0
                  end
          return nil unless value.is_a?(Integer) && value >= 0

          counts[name] = value
        end
        counts
      end

      # @rbs (Hash[untyped, untyped], Symbol) -> untyped
      def state_value(state, key)
        return state[key] if state.key?(key)

        state[key.to_s]
      end
    end
  end

  if Trustmark.enabled?
    require_relative 'contracts/bayes_transition_checker'
    require_relative 'contracts/logistic_regression_checker'
    require_relative 'contracts/knn_checker'
    require_relative 'contracts/lsi_checker'
    require_relative 'contracts/tfidf_checker'
    require_relative 'contracts/runtime_checker'
  end

  private_constant :Contracts
end
