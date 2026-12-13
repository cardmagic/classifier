# rbs_inline: enabled

module Classifier
  # Saving for the classifiers that guard their state with Mutex_m.
  #
  # Saves of one classifier run one at a time, so an older snapshot can never
  # be written after a newer one. The snapshot is taken under the classifier's
  # lock, and the write runs outside it, so training is not blocked by slow
  # storage. While the write runs the classifier counts as unsaved, so #reload
  # refuses. Training that lands during the write, or a write that raises,
  # leaves the classifier dirty afterwards.
  #
  # @rbs module-self Mutex_m
  module LockedSave
    # @rbs @dirty: bool
    # @rbs @saving: bool?
    # @rbs @save_lock: Thread::Mutex?

    # @rbs!
    #   # The hash #as_json returns, built without taking the lock.
    #   def as_json_unlocked: () -> untyped

    private

    # Yields the JSON to write and returns what the block returns.
    # @rbs [T] () { (String) -> T } -> T
    def write_snapshot
      save_lock.synchronize do
        json = synchronize do
          snapshot = as_json_unlocked.to_json
          @dirty = false
          @saving = true
          snapshot
        end
        begin
          yield json
        rescue Exception # rubocop:disable Lint/RescueException -- re-raised; any failed write must stay unsaved
          synchronize { @dirty = true }
          raise
        ensure
          synchronize { @saving = false }
        end
      end
    end

    # True while a save is writing a snapshot that storage has not taken yet.
    # @rbs () -> bool
    def saving?
      @saving == true
    end

    # Orders saves of this classifier. Made on first use, so Marshal, which
    # dumps only the model's own fields, never sees it.
    # @rbs () -> Thread::Mutex
    def save_lock
      synchronize { @save_lock ||= Mutex.new }
    end
  end
end
