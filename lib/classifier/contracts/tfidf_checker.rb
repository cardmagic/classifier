# rbs_inline: enabled

module Classifier
  module Contracts
    # Runtime contracts for TFIDF fit and transform boundaries: document-frequency
    # bounds, vocabulary/IDF consistency, finite weights, and L2 normalization.
    # Active only when CLASSIFIER_TRUSTMARK=1.
    class TFIDFChecker
      extend Trustmark

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.fit_transition_valid?(before, after)
        new.fit_transition_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def self.transform_result_valid?(state)
        new.transform_result_valid?(state)
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && TFIDFChecker.fit_transition_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_fit_transition(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs state: Hash
        returns Hash
        requires { |state| state.is_a?(Hash) && state.frozen? }
        ensures { |_state, result| TFIDFChecker.transform_result_valid?(result) }
      end
      # @rbs (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_transform_result(state)
        state
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def fit_transition_valid?(before, after)
        num_docs = before[:document_count]
        return false unless num_docs.is_a?(Integer) && num_docs.positive?
        return false unless after[:fitted] == true && after[:dirty] == true && after[:num_documents] == num_docs

        vocabulary = after[:vocabulary]
        idf = after[:idf]
        return false unless vocabulary_and_idf_consistent?(vocabulary, idf, num_docs, before[:document_frequencies])

        df_bounds_respected?(before[:document_frequencies], vocabulary, before[:min_df_bound], before[:max_df_bound])
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def transform_result_valid?(state)
        vector = state[:vector]
        vocabulary = state[:vocabulary]
        return false unless vector.is_a?(Hash) && vocabulary.is_a?(Hash)
        return true if vector.empty?
        return false unless vector.keys.all? { |term| term.is_a?(Symbol) && vocabulary.key?(term) }
        return false unless vector.values.all? { |weight| finite_positive_unit_weight?(weight) }

        norm = Math.sqrt(vector.values.sum { |weight| weight * weight })
        (norm - 1.0).abs <= 1e-9
      end

      private

      # @rbs (untyped, untyped, Integer, untyped) -> bool
      def vocabulary_and_idf_consistent?(vocabulary, idf, num_docs, document_frequencies)
        return false unless vocabulary.is_a?(Hash) && idf.is_a?(Hash) && document_frequencies.is_a?(Hash)
        return false unless vocabulary.keys.all?(Symbol) && vocabulary.keys.sort == idf.keys.sort
        return false unless vocabulary.values.sort == (0...vocabulary.size).to_a

        idf_values_valid?(idf, num_docs, document_frequencies)
      end

      # @rbs (Hash[Symbol, untyped], Integer, Hash[Symbol, untyped]) -> bool
      def idf_values_valid?(idf, num_docs, document_frequencies)
        idf.all? do |term, weight|
          df = document_frequencies[term]
          valid_idf_weight?(df, weight, num_docs)
        end
      end

      # @rbs (untyped, untyped, Integer) -> bool
      def valid_idf_weight?(doc_freq, weight, num_docs)
        return false unless doc_freq.is_a?(Integer) && doc_freq.between?(1, num_docs) && weight.is_a?(Float) && weight.finite?

        expected = Math.log((num_docs + 1).to_f / (doc_freq + 1)) + 1.0
        (weight - expected).abs <= 1e-12
      end

      # @rbs (Hash[Symbol, Integer], Hash[Symbol, Integer], Integer, Integer) -> bool
      def df_bounds_respected?(document_frequencies, vocabulary, min_bound, max_bound)
        expected = document_frequencies.select { |_, df| df.between?(min_bound, max_bound) }.keys.sort
        vocabulary.keys.sort == expected
      end

      # @rbs (untyped) -> bool
      def finite_positive_unit_weight?(value)
        value.is_a?(Float) && value.finite? && value.positive? && value <= 1.0 + 1e-9
      end
    end
  end
end
