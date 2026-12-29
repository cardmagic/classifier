# rbs_inline: enabled

module Classifier
  module Contracts
    # Runtime contracts for shared storage, locked saves, checkpoints, and
    # parallel batch classification boundaries. Active only when CLASSIFIER_TRUSTMARK=1.
    class RuntimeChecker
      extend Trustmark

      VALID_BATCH_MODES = %i[serial hybrid full].freeze

      # @rbs (Hash[Symbol, untyped], Array[untyped]) -> bool
      def self.parallel_batch_valid?(request, result)
        new.parallel_batch_valid?(request, result)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.locked_save_valid?(before, after)
        new.locked_save_valid?(before, after)
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def self.checkpoint_restore_valid?(before, after)
        new.checkpoint_restore_valid?(before, after)
      end

      contract do
        inputs request: Hash, result: Array
        returns Array
        requires { |request, _result| request.frozen? && request[:input_size].is_a?(Integer) && request[:input_size] >= 0 }
        ensures { |request, result, output| output.equal?(result) && RuntimeChecker.parallel_batch_valid?(request, output) }
      end
      # @rbs (Hash[Symbol, untyped], Array[String]) -> Array[String]
      def check_parallel_batch(request, result) # rubocop:disable Lint/UnusedMethodArgument
        result
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && RuntimeChecker.locked_save_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_locked_save(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      contract do
        inputs before: Hash, after: Hash
        returns Hash
        requires { |before, after| before.frozen? && after.frozen? }
        ensures { |before, after, result| result.equal?(after) && RuntimeChecker.checkpoint_restore_valid?(before, after) }
      end
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
      def check_checkpoint_restore(before, after) # rubocop:disable Lint/UnusedMethodArgument
        after
      end

      # @rbs (Hash[Symbol, untyped], Array[untyped]) -> bool
      def parallel_batch_valid?(request, result)
        result.size == request[:input_size] &&
          result.all?(String) &&
          VALID_BATCH_MODES.include?(request[:mode])
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def locked_save_valid?(before, after)
        return false unless before[:saving] == false && after[:saving] == false

        after[:completed] ? true : after[:dirty] == true
      end

      # @rbs (Hash[Symbol, untyped], Hash[Symbol, untyped]) -> bool
      def checkpoint_restore_valid?(before, after)
        before[:original_storage_id] == after[:restored_storage_id] && after[:storage_preserved] == true
      end
    end
  end
end
