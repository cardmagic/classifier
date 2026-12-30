# rbs_inline: enabled

require_relative '../contracts'

module Classifier
  module ParallelBatch
    # Pure scalar integer partition and worker-count helpers for ParallelBatch,
    # verified with Z3. Kept in a dedicated file so `trustmark verify` checks an
    # exact proof inventory.
    module PartitionMath
      extend Trustmark

      private

      # Trustmark's Z3 subset models explicit comparisons and single-level if/else expressions.
      # rubocop:disable Style/ComparableBetween, Style/MinMaxComparison

      # Ensures detected processor count is at least 1 before capping to MAX_DEFAULT_WORKERS.
      contract do
        inputs processor_count: Integer
        returns Integer
        ensures { |_processor_count, result| result >= 1 }
        ensures do |processor_count, result|
          (processor_count < 1 && result == 1) || (processor_count >= 1 && result == processor_count)
        end
        pure
      end
      # @rbs (Integer) -> Integer
      def positive_worker_count(processor_count)
        if processor_count < 1
          1
        else
          processor_count
        end
      end

      # Caps a positive worker count at MAX_DEFAULT_WORKERS (8).
      contract do
        inputs worker_count: Integer
        returns Integer
        requires { |worker_count| worker_count >= 1 }
        ensures { |_worker_count, result| result >= 1 && result <= 8 }
        ensures do |worker_count, result|
          (worker_count <= 8 && result == worker_count) || (worker_count > 8 && result == 8)
        end
        pure
      end
      # @rbs (Integer) -> Integer
      def clamped_default_workers(worker_count)
        if worker_count <= 8
          worker_count
        else
          8
        end
      end

      # Bounds requested_workers to at most item_count while keeping at least 1 worker.
      contract do
        inputs requested_workers: Integer, item_count: Integer
        returns Integer
        requires { |requested_workers, item_count| requested_workers >= 1 && item_count >= 1 }
        ensures do |requested_workers, item_count, result|
          result >= 1 && result <= item_count && result <= requested_workers &&
            ((requested_workers <= item_count && result == requested_workers) ||
             (requested_workers > item_count && result == item_count))
        end
        pure
      end
      # @rbs (Integer, Integer) -> Integer
      def bounded_worker_count(requested_workers, item_count)
        if requested_workers <= item_count
          requested_workers
        else
          item_count
        end
      end

      # Computes the exclusive end index for a slice starting at offset of length at
      # most slice_size within item_count elements. Guarantees strict forward progress
      # and in-bounds slicing.
      contract do
        inputs offset: Integer, slice_size: Integer, item_count: Integer
        returns Integer
        requires { |offset, slice_size, item_count| offset >= 0 && offset < item_count && slice_size >= 1 }
        ensures do |offset, slice_size, item_count, result|
          result > offset && result <= item_count && result - offset <= slice_size &&
            ((offset + slice_size <= item_count && result == offset + slice_size) ||
             (offset + slice_size > item_count && result == item_count))
        end
        pure
      end
      # @rbs (Integer, Integer, Integer) -> Integer
      def slice_end_index(offset, slice_size, item_count)
        if offset + slice_size <= item_count
          offset + slice_size
        else
          item_count
        end
      end

      # rubocop:enable Style/ComparableBetween, Style/MinMaxComparison
    end
  end
end
