# rbs_inline: enabled

require_relative 'parallel_batch/partition_math'

module Classifier
  # Runs Bayes#classify_batch and LogisticRegression#classify_batch.
  #
  # With +parallel: true+ the batch is split across Ractors when Ruby can run
  # them safely, in one of two modes:
  #
  # - +:full+ (Ruby 4.0 and newer only): the tokenizer is Ractor-shareable and
  #   passes a one-document probe, so workers tokenize and score.
  # - +:hybrid+: the calling Ractor tokenizes every text (the built-in
  #   stemming pipeline only works there) and workers score the terms.
  #   This is the only parallel mode on Ruby 3.3 and 3.4, where the batch
  #   never runs a tokenizer, a probe, or any Regexp outside the main Ractor:
  #   Regexp matching in a non-main Ractor crashed Ruby 3.3 and 3.4 in about
  #   a third of the test processes that exercised it, and never on 4.0.
  #
  # Anything else runs the batch serially, exactly as
  # <tt>texts.map { |t| model.classify(t) }</tt>. Every mode returns the same
  # labels, because workers score a frozen copy of the model with the same
  # class methods that +classify+ uses.
  #
  # Workers never build, load, or restore a model or tokenizer, and never
  # call Classifier.config: the snapshot carries +min_word_length+ as a plain
  # value.
  module ParallelBatch
    # The oldest Ruby the parallel path runs on. Older Rubies run serially.
    MIN_RUBY_VERSION = '3.3'.freeze

    # The oldest Ruby on which workers may run a tokenizer (full parallel).
    # Below it, +parallel: true+ is hybrid at most. A deliberate deviation
    # from the 3.3 gate of issue #237; see the notes in docs/batch-classification.md.
    FULL_PARALLEL_MIN_RUBY_VERSION = '4.0'.freeze

    # Batches smaller than this run serially. Measured with
    # benchmarks/classify_batch.rb on Ruby 4.0: below about 256 short texts
    # (SMS messages), starting Ractors cost more than they saved.
    MIN_PARALLEL_BATCH = 256

    # The default for +workers:+ is the number of processors, capped here.
    MAX_DEFAULT_WORKERS = 8

    THREAD_KEY = :classifier_classify_batch_mode #: Symbol
    private_constant :THREAD_KEY

    extend PartitionMath

    class << self
      # The mode the last classify_batch call on the current thread used:
      # +:serial+, +:hybrid+, or +:full+. A diagnostic and test seam; it does
      # not change any result.
      # @rbs () -> Symbol?
      def last_mode
        Thread.current[THREAD_KEY]
      end

      # The running Ruby version (a seam, so tests can simulate an older Ruby).
      # @rbs () -> String
      def ruby_version
        RUBY_VERSION
      end

      # How to wait for a Ractor's result on this Ruby: +:value+ (Ruby 4.0
      # and newer), +:take+ (Ruby 3.3 and 3.4), or nil when there is no
      # usable Ractor (a seam, so tests can simulate that).
      # @rbs () -> Symbol?
      def ractor_api
        return nil unless defined?(::Ractor) && ::Ractor.respond_to?(:new) && ::Ractor.respond_to?(:make_shareable)
        return :value if ::Ractor.method_defined?(:value)

        :take if ::Ractor.method_defined?(:take)
      end

      # True when this Ruby can run the parallel path.
      # @rbs () -> bool
      def available?
        !ractor_api.nil? && Gem::Version.new(ruby_version) >= Gem::Version.new(MIN_RUBY_VERSION)
      end

      # True when workers may run a tokenizer: Ruby 4.0 and newer, which has
      # the +value+ API. On Ruby 3.3 and 3.4 this is false, so a batch is
      # hybrid and no Regexp runs in a worker.
      # @rbs () -> bool
      def full_parallel_supported?
        ractor_api == :value && Gem::Version.new(ruby_version) >= Gem::Version.new(FULL_PARALLEL_MIN_RUBY_VERSION)
      end

      # The number of workers used when +workers:+ is nil.
      # @rbs () -> Integer
      def default_workers
        require 'etc'
        clamped_default_workers(positive_worker_count(Etc.nprocessors))
      end

      # Classifies +texts+ for +model+. The model passes its scoring class
      # (+scorer+, which responds to +batch_label(snapshot, term_counts)+), its
      # tokenizer, a callable that returns a copy of its scoring state (or nil
      # when it cannot run in parallel), and a block that classifies one text
      # serially.
      # @rbs (untyped, parallel: bool, workers: Integer?, scorer: untyped, tokenizer: untyped,
      #       snapshot: ^() -> Hash[Symbol, untyped]?) { (untyped) -> String } -> Array[String]
      def classify(texts, parallel:, workers:, scorer:, tokenizer:, snapshot:, &serial) # rubocop:disable Metrics/ParameterLists
        unless workers.nil? || (workers.is_a?(Integer) && workers.positive?)
          raise ArgumentError, "workers must be a positive Integer or nil, got #{workers.inspect}"
        end

        texts = texts.to_a
        labels = parallel_labels(texts, workers, scorer, tokenizer, snapshot) if parallel
        unless labels
          Thread.current[THREAD_KEY] = :serial
          labels = texts.map(&serial)
        end
        if Trustmark.enabled?
          Contracts::RuntimeChecker.new.check_parallel_batch(
            { input_size: texts.size, mode: Thread.current[THREAD_KEY] }.freeze,
            labels
          )
        end
        labels
      end

      private

      # Returns the labels, or nil when the batch must run serially.
      # @rbs (Array[untyped], Integer?, untyped, untyped, ^() -> Hash[Symbol, untyped]?) -> Array[String]?
      def parallel_labels(texts, workers, scorer, tokenizer, snapshot)
        return nil unless eligible?(texts)

        state = shareable_snapshot(snapshot, tokenizer)
        return nil unless state

        workers = bounded_worker_count(workers || default_workers, texts.size)
        mode = :full
        labels = Workers.run(texts, workers, scorer, state, tokenizer) if full_parallel?(tokenizer, texts)
        unless labels
          # Hybrid: tokenize here, score in the workers.
          mode = :hybrid
          items = ::Ractor.make_shareable(texts.map { |text| term_counts(state, tokenizer, text) })
          labels = Workers.run(items, workers, scorer, state, nil)
        end
        Thread.current[THREAD_KEY] = mode if labels
        labels
      rescue StandardError
        nil # any failure here reruns the batch serially, which raises a real error in the caller
      end

      # True when the batch is big enough, holds only Strings (anything else
      # runs serially, so the error serial raises is raised), and Ruby can
      # run Ractors.
      # @rbs (Array[untyped]) -> bool
      def eligible?(texts)
        texts.size >= MIN_PARALLEL_BATCH && texts.all?(String) && available?
      end

      # The model's snapshot made shareable, or nil when there is none or it
      # or the tokenizer holds a Classifier::Linalg object, which workers must
      # never touch.
      # @rbs (^() -> Hash[Symbol, untyped]?, untyped) -> Hash[Symbol, untyped]?
      def shareable_snapshot(snapshot, tokenizer)
        state = snapshot.call
        return nil if state.nil? || LinalgCheck.holds_linalg?(tokenizer) || LinalgCheck.holds_linalg?(state)

        ::Ractor.make_shareable(state)
      end

      # Term counts as the model's own tokenize computes them, with the
      # tokenizer and min_word_length captured in the snapshot.
      # @rbs (Hash[Symbol, untyped], untyped, String) -> Hash[Symbol, Integer]
      def term_counts(state, tokenizer, text)
        tokenizer ? Tokenizer.term_counts(tokenizer, text) : text.word_hash(state[:min_word_length])
      end

      # True when workers may run +tokenizer+: Ruby 4.0 or newer (decided
      # here, on the main Ractor, before anything starts), the tokenizer is
      # shareable, and a probe Ractor tokenizes a document as this Ractor
      # does. The built-in pipeline (nil) never runs in workers. On Ruby 3.3
      # and 3.4 this returns false without starting a Ractor.
      # @rbs (untyped, Array[String]) -> bool
      def full_parallel?(tokenizer, texts)
        return false unless full_parallel_supported?
        return false if tokenizer.nil? || !::Ractor.shareable?(tokenizer)

        probe_matches?(tokenizer, texts)
      end

      # True when a Ractor tokenizes a probe document exactly as this one does.
      # The probe is the first text that yields terms. If
      # the probe passes but a worker still fails (a tokenizer can fail on
      # input the probe did not exercise), the batch runs hybrid instead.
      # Every probe call gets its own copy of the text, so a tokenizer that
      # modifies its argument cannot change what is classified.
      # @rbs (untyped, Array[String]) -> bool
      def probe_matches?(tokenizer, texts)
        text = texts.find { |item| !Tokenizer.term_counts(tokenizer, item.dup).empty? } || texts.first.to_s

        probe = ::Ractor.new(tokenizer, text.dup) do |tok, sample|
          ::Classifier::Tokenizer.term_counts(tok, sample)
        rescue Exception # rubocop:disable Lint/RescueException
          nil # a failed probe returns nil instead of raising, so nothing is printed
        end
        Workers.result(probe) == Tokenizer.term_counts(tokenizer, text.dup)
      rescue StandardError
        false
      end
    end

    # Starts the worker Ractors and collects their labels.
    module Workers
      extend PartitionMath

      class << self
        # Splits +items+ into contiguous slices, one per worker, and returns the
        # labels in input order, or nil if any worker failed.
        # @rbs (Array[untyped], Integer, untyped, Hash[Symbol, untyped], untyped) -> Array[String]?
        def run(items, workers, scorer, state, tokenizer)
          ractors = [] #: Array[untyped]
          slice_size = (items.size / workers.to_f).ceil
          offset = 0
          begin
            while offset < items.size
              end_index = slice_end_index(offset, slice_size, items.size)
              slice = items[offset...end_index] or break
              ractors << start_worker(slice, scorer, state, tokenizer)
              offset = end_index
            end
          rescue StandardError
            # Wait for the workers that did start, so none is left running.
            ractors.each { |ractor| result(ractor) }
            return nil
          end
          outputs = ractors.map { |ractor| result(ractor) }
          outputs.all?(Array) ? outputs.flatten(1) : nil
        end

        # @rbs (Array[untyped], untyped, Hash[Symbol, untyped], untyped) -> untyped
        def start_worker(slice, scorer, state, tokenizer)
          ::Ractor.new(slice, scorer, state, tokenizer) do |list, klass, snap, tok|
            list.map do |item|
              klass.batch_label(snap, tok ? ::Classifier::Tokenizer.term_counts(tok, item) : item)
            end
          rescue Exception # rubocop:disable Lint/RescueException
            nil # the caller falls back (full to hybrid, hybrid to serial), so serial raises any real error
          end
        end

        # The value a Ractor returned, or nil if it raised.
        # @rbs (untyped) -> untyped
        def result(ractor)
          ractor.public_send(ParallelBatch.ractor_api || :take)
        rescue StandardError
          nil
        end
      end
    end

    # Finds Classifier::Linalg objects (the native backend, which is not
    # Ractor-safe) inside a snapshot or tokenizer.
    module LinalgCheck
      class << self
        # True when +object+ holds a Classifier::Linalg object anywhere inside it.
        # @rbs (untyped) -> bool
        def holds_linalg?(object)
          return false unless defined?(::Classifier::Linalg)

          seen = {} #: Hash[untyped, bool]
          seen.compare_by_identity
          stack = [object]
          until stack.empty?
            item = stack.pop
            next if item.nil? || item.is_a?(Symbol) || item.is_a?(Numeric) || item.is_a?(String) || seen.key?(item)

            seen[item] = true
            return true if linalg?(item)

            stack.concat(children(item))
          end
          false
        end

        # @rbs (untyped) -> bool
        def linalg?(item)
          item.class.name.to_s.start_with?('Classifier::Linalg::')
        end

        # @rbs (untyped) -> Array[untyped]
        def children(item)
          case item
          when Hash then item.keys + item.values
          when Array then item
          when Module then []
          else item.instance_variables.map { |name| item.instance_variable_get(name) }
          end
        end
      end
    end
  end
end
