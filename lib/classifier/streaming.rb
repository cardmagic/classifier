# rbs_inline: enabled

require_relative 'contracts'
require_relative 'streaming/progress'
require_relative 'streaming/line_reader'
require_relative 'streaming/multi_io'

module Classifier
  # Streaming module provides memory-efficient training capabilities for classifiers.
  # Include this module in a classifier to add streaming and batch training methods.
  #
  # @example Including in a classifier
  #   class MyClassifier
  #     include Classifier::Streaming
  #   end
  #
  # @example Streaming training
  #   classifier.train_from_stream(:category, File.open('corpus.txt'))
  #
  # @example Batch training with progress
  #   classifier.train_batch(:category, documents, batch_size: 100) do |progress|
  #     puts "#{progress.percent}% complete"
  #   end
  module Streaming
    # Default batch size for streaming operations
    DEFAULT_BATCH_SIZE = 100

    # Trains the classifier from an IO stream.
    # Each line in the stream is treated as a separate document.
    #
    # @rbs (?(Symbol | String | nil), ?IO?, ?batch_size: Integer, **IO) { (Progress) -> void } -> void
    def train_from_stream(category = nil, io = nil, batch_size: DEFAULT_BATCH_SIZE, **categories, &block)
      raise NotImplementedError, "#{self.class} must implement train_from_stream"
    end

    # Trains the classifier with an array of documents in batches.
    # Supports both positional and keyword argument styles.
    #
    # @example Positional style
    #   classifier.train_batch(:spam, documents, batch_size: 100)
    #
    # @example Keyword style
    #   classifier.train_batch(spam: documents, ham: other_docs, batch_size: 100)
    #
    # @rbs (?(Symbol | String)?, ?Array[String]?, ?batch_size: Integer, **Array[String]) { (Progress) -> void } -> void
    def train_batch(category = nil, documents = nil, batch_size: DEFAULT_BATCH_SIZE, **categories, &block)
      raise NotImplementedError, "#{self.class} must implement train_batch"
    end

    # Saves a checkpoint of the current training state.
    # Requires a storage backend to be configured.
    #
    # @rbs (String) -> void
    def save_checkpoint(checkpoint_id)
      raise ArgumentError, 'No storage configured' unless respond_to?(:storage) && storage

      checkpoint_storage = checkpoint_storage_for(checkpoint_id)
      return __send__(:write_snapshot) { |json| checkpoint_storage.write(json) } if respond_to?(:write_snapshot, true)
      return checkpoint_storage.write(to_json) if custom_to_json?

      save_checkpoint_on_copy(checkpoint_id, checkpoint_storage)
    end

    # Lists available checkpoints.
    # Requires a storage backend to be configured.
    #
    # @rbs () -> Array[String]
    def list_checkpoints
      raise ArgumentError, 'No storage configured' unless respond_to?(:storage) && storage

      case storage
      when Storage::File
        file_storage = storage #: Storage::File
        dir = File.dirname(file_storage.path)
        base = File.basename(file_storage.path, '.*')
        ext = File.extname(file_storage.path)

        pattern = File.join(dir, "#{base}_checkpoint_*#{ext}")
        Dir.glob(pattern).map do |path|
          File.basename(path, ext).sub(/^#{Regexp.escape(base)}_checkpoint_/, '')
        end.sort
      else
        []
      end
    end

    # Deletes a checkpoint.
    #
    # @rbs (String) -> void
    def delete_checkpoint(checkpoint_id)
      raise ArgumentError, 'No storage configured' unless respond_to?(:storage) && storage

      checkpoint_storage = checkpoint_storage_for(checkpoint_id)
      checkpoint_storage.delete if checkpoint_storage.exists?
    end

    private

    # True when this classifier defines its own #to_json rather than inheriting
    # JSON's generic Object#to_json fallback.
    # @rbs () -> bool
    def custom_to_json?
      return false unless respond_to?(:to_json)

      owner = method(:to_json).owner
      owner != Object && owner != Kernel && !owner.name.to_s.start_with?('JSON::')
    end

    # Fallback for custom classifiers that implement #storage= and #save
    # without LockedSave or a custom #to_json. Saves through a shallow copy so
    # this instance's public storage is never mutated.
    # @rbs (String, Storage::Base) -> void
    def save_checkpoint_on_copy(checkpoint_id, checkpoint_storage)
      original_storage = storage
      before = Trustmark.enabled? ? { checkpoint_id: checkpoint_id, original_storage_id: original_storage.object_id }.freeze : nil

      begin
        copy = clone(freeze: false) #: untyped
        copy.__send__(:storage=, checkpoint_storage)
        copy.__send__(:save)
      ensure
        check_checkpoint_restore(before, original_storage)
      end
    end

    # @rbs (Hash[Symbol, untyped]?, untyped) -> void
    def check_checkpoint_restore(before, original_storage)
      return unless before

      after = { restored_storage_id: storage.object_id, storage_preserved: storage.equal?(original_storage) }.freeze
      Contracts::RuntimeChecker.new.check_checkpoint_restore(before, after)
    end

    # @rbs (String) -> String
    def checkpoint_path_for(checkpoint_id)
      raise ArgumentError, 'Storage must be File storage for checkpoints' unless storage.is_a?(Storage::File)

      file_storage = storage #: Storage::File
      dir = File.dirname(file_storage.path)
      base = File.basename(file_storage.path, '.*')
      ext = File.extname(file_storage.path)

      File.join(dir, "#{base}_checkpoint_#{checkpoint_id}#{ext}")
    end

    # @rbs (String) -> Storage::Base
    def checkpoint_storage_for(checkpoint_id)
      case storage
      when Storage::File
        Storage::File.new(path: checkpoint_path_for(checkpoint_id))
      else
        raise ArgumentError, "Checkpoints not supported for #{storage.class}"
      end
    end
  end
end
