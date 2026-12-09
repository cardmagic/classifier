# rbs_inline: enabled

module Classifier
  # Runs Bayes#classify_batch and LogisticRegression#classify_batch.
  #
  # With +parallel: true+ the batch is split across Ractors when Ruby can run
  # them safely, in one of two modes:
  #
  # - +:full+: the tokenizer is Ractor-shareable and passes a one-document
  #   probe, so workers tokenize and score.
  # - +:hybrid+: the calling Ractor tokenizes every text (the built-in
  #   fast-stemmer pipeline only works there) and workers score the terms.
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

    # Batches smaller than this run serially. Measured with
    # benchmarks/classify_batch.rb on Ruby 4.0: below about 256 short texts
    # (SMS messages), starting Ractors cost more than they saved.
    MIN_PARALLEL_BATCH = 256

    # The default for +workers:+ is the number of processors, capped here.
    MAX_DEFAULT_WORKERS = 8

    THREAD_KEY = :classifier_classify_batch_mode #: Symbol
    private_constant :THREAD_KEY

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

      # The number of workers used when +workers:+ is nil.
      # @rbs () -> Integer
      def default_workers
        require 'etc'
        Etc.nprocessors.clamp(1, MAX_DEFAULT_WORKERS)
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
        return labels if labels

        Thread.current[THREAD_KEY] = :serial
        texts.map(&serial)
      end

      private

      # Returns the labels, or nil when the batch must run serially.
      # @rbs (Array[untyped], Integer?, untyped, untyped, ^() -> Hash[Symbol, untyped]?) -> Array[String]?
      def parallel_labels(texts, workers, scorer, tokenizer, snapshot)
        return nil unless eligible?(texts)

        state = shareable_snapshot(snapshot, tokenizer)
        return nil unless state

        workers = (workers || default_workers).clamp(1, texts.size)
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

      # True when +tokenizer+ is shareable and tokenizes a probe document in
      # a Ractor exactly as it does here. The probe is the first text that
      # yields terms. The built-in pipeline (nil) never runs in workers. If
      # the probe passes but a worker still fails (a tokenizer can fail on
      # input the probe did not exercise), the batch runs hybrid instead.
      # Every probe call gets its own copy of the text, so a tokenizer that
      # modifies its argument cannot change what is classified.
      # @rbs (untyped, Array[String]) -> bool
      def full_parallel?(tokenizer, texts)
        return false if tokenizer.nil? || !::Ractor.shareable?(tokenizer)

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
      class << self
        # Splits +items+ into contiguous slices, one per worker, and returns the
        # labels in input order, or nil if any worker failed.
        # @rbs (Array[untyped], Integer, untyped, Hash[Symbol, untyped], untyped) -> Array[String]?
        def run(items, workers, scorer, state, tokenizer)
          ractors = [] #: Array[untyped]
          begin
            items.each_slice((items.size / workers.to_f).ceil) do |slice|
              ractors << start_worker(slice, scorer, state, tokenizer)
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
