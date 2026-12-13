# rbs_inline: enabled

module Classifier
  # Saving for the classifiers that guard their state with Mutex_m.
  #
  # The snapshot is taken, and the classifier marked clean, under the lock;
  # the write itself runs outside it, so training is not blocked by slow
  # storage. Training that lands during the write marks the classifier dirty
  # again, and so does a failed write, so neither is ever reported as saved.
  #
  # @rbs module-self Mutex_m
  module LockedSave
    # @rbs @dirty: bool

    # @rbs!
    #   # The hash #as_json returns, built without taking the lock.
    #   def as_json_unlocked: () -> untyped

    private

    # Yields the JSON to write and returns what the block returns.
    # @rbs [T] () { (String) -> T } -> T
    def write_snapshot
      json = synchronize do
        snapshot = as_json_unlocked.to_json
        @dirty = false
        snapshot
      end
      begin
        yield json
      rescue Exception # rubocop:disable Lint/RescueException -- re-raised; any failed write must stay unsaved
        synchronize { @dirty = true }
        raise
      end
    end
  end
end
