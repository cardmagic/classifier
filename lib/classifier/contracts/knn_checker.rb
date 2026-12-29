# rbs_inline: enabled

module Classifier
  module Contracts
    # Runtime contracts for KNN classification, neighbor ordering, noise filtering,
    # and deterministic tie-breaking. Active only when CLASSIFIER_TRUSTMARK=1.
    class KNNChecker
      extend Trustmark

      # @rbs (Hash[Symbol, untyped]) -> bool
      def self.classification_valid?(state)
        new.classification_valid?(state)
      end

      contract do
        inputs state: Hash
        returns Hash
        requires { |state| state.is_a?(Hash) && state.frozen? }
        ensures { |_state, result| KNNChecker.classification_valid?(result) }
      end
      # @rbs (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_classification(state)
        state
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def classification_valid?(state)
        k = state[:k]
        item_count = state[:item_count]
        result = state[:result]
        return false unless k.is_a?(Integer) && k.positive? && item_count.is_a?(Integer) && item_count >= 0
        return false unless result.is_a?(Hash)

        neighbors = result[:neighbors]
        return false unless neighbors_valid?(neighbors, k, item_count, state[:query])

        votes = result[:votes]
        return empty_result_valid?(result) if neighbors.empty? || votes.empty?

        votes_and_winner_valid?(result, neighbors, state[:noise_similarity], state[:weighted])
      end

      private

      # @rbs (untyped, Integer, Integer, untyped) -> bool
      def neighbors_valid?(neighbors, k, item_count, query) # rubocop:disable Naming/MethodParameterName
        return false unless neighbors.is_a?(Array) && neighbors.size <= k && neighbors.size <= item_count
        return false unless neighbors.all? { |n| n.is_a?(Hash) && finite_number?(n[:similarity]) && n[:item] != query }

        neighbors.each_cons(2).all? { |left, right| left[:similarity] >= right[:similarity] }
      end

      # @rbs (Hash[Symbol, untyped]) -> bool
      def empty_result_valid?(result)
        result[:category].nil? && result[:votes].is_a?(Hash) && result[:votes].empty? && result[:confidence] == 0.0
      end

      # @rbs (Hash[Symbol, untyped], Array[Hash[Symbol, untyped]], Float, bool) -> bool
      def votes_and_winner_valid?(result, neighbors, noise_similarity, weighted)
        votes = result[:votes]
        winner = result[:category]
        confidence = result[:confidence]
        return false unless votes.is_a?(Hash) && votes.values.all? { |value| finite_number?(value) }
        return false unless votes == expected_votes(neighbors, noise_similarity, weighted)

        best_key, best_value = votes.max_by { |_, value| value }
        return false unless winner == best_key && votes[winner] == best_value
        return false unless finite_number?(confidence)

        confidence_valid?(votes, winner, confidence)
      end

      # @rbs (Array[Hash[Symbol, untyped]], Float, bool) -> Hash[untyped, Float]
      def expected_votes(neighbors, noise_similarity, weighted)
        similar = neighbors.select { |neighbor| neighbor[:similarity] > noise_similarity }
        voters = similar.empty? ? neighbors : similar
        votes = Hash.new(0.0)
        voters.each do |neighbor|
          category = neighbor[:category]
          next unless category

          votes[category] += weighted ? neighbor[:similarity] : 1.0
        end
        votes
      end

      # @rbs (Hash[untyped, Float], untyped, Float) -> bool
      def confidence_valid?(votes, winner, confidence)
        total = votes.values.sum
        return confidence == 0.0 unless total.positive?

        expected = votes[winner] / total.to_f
        return false unless (confidence - expected).abs <= 1e-12
        return true unless votes.values.all? { |value| value >= 0.0 }

        confidence.between?(0.0, 1.0)
      end

      # @rbs (untyped) -> bool
      def finite_number?(value)
        value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
      end
    end
  end
end
