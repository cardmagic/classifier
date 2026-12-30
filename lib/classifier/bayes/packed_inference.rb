# rbs_inline: enabled

require_relative 'packed_layout_math'

module Classifier
  class Bayes
    # A read-only inference snapshot of a trained Bayes model. The packed
    # rows contain precomputed log likelihoods, not training counts.
    class PackedInference
      include PackedLayoutMath

      ROW_WIDTH = 8
      MAX_SPAN = 32
      MAX_BATCH_ROWS = 4096
      PACKED_ARENA_VERSION = '~> 0.3.0'.freeze

      # @rbs @names: Array[String]
      # @rbs @priors: Array[Float]
      # @rbs @word_rows: Hash[Symbol, Integer]
      # @rbs @unknown: Integer
      # @rbs @width: Integer
      # @rbs @span: Integer
      # @rbs @rows: untyped
      # @rbs @tokenizer: untyped
      # @rbs @min_word_length: Integer
      # @rbs @lock: Thread::Mutex
      # @rbs @closed: bool
      # @rbs @source_categories: Array[Hash[Symbol, Integer]]?
      # @rbs @totals: Array[Float]
      # @rbs @category_counts: Hash[String, Integer]?
      # @rbs @counts_valid: bool?

      # @rbs (Hash[Symbol, untyped], untyped, ?lazy: bool) -> void
      def initialize(snapshot, tokenizer, lazy: false)
        categories = snapshot[:categories]
        keys = categories.keys
        @names = keys.map { |key| key.to_s.freeze }.freeze
        @width, @span = layout(keys.size)
        initialize_scoring_tables(keys, snapshot, tokenizer)
        initialize_rows(categories.values, snapshot[:vocab_size], lazy)
      end

      # Scores exactly the distinct terms that Bayes#classifications scores.
      # @rbs (String) -> Hash[String, Float]
      def classifications(text)
        @lock.synchronize do
          raise IOError, 'Packed inference is closed' if @closed

          words = (@tokenizer ? Tokenizer.term_counts(@tokenizer, text) : text.word_hash(@min_word_length)).keys
          score_terms(words)
        end
      end

      # Internal entry point for Bayes, whose live tokenizer has already run.
      # @rbs (Array[Symbol]) -> Hash[String, Float]
      def classifications_for_words(words)
        @lock.synchronize do
          raise IOError, 'Packed inference is closed' if @closed

          score_terms(words)
        end
      end

      # @rbs (String) -> String
      def classify(text)
        Bayes.best_label(classifications(text))
      end

      # Serial inference in input order; the packed arena is not shared across
      # Ractors. The original Bayes#classify_batch is unchanged.
      # @rbs (Array[String]) -> Array[String]
      def classify_batch(texts)
        texts.map { |text| classify(text) }
      end

      # Release the arena's native storage. Calling close twice is harmless.
      # @rbs () -> void
      def close
        @lock.synchronize do
          unless @closed
            @rows.close
            @source_categories = nil
            @closed = true
          end
        end
      end

      # @rbs () -> bool
      def closed?
        @lock.synchronize { @closed }
      end

      private

      # @rbs (Array[Symbol], Hash[Symbol, untyped], untyped) -> void
      def initialize_scoring_tables(keys, snapshot, tokenizer)
        if Trustmark.enabled?
          @category_counts = contract_category_counts(keys, snapshot[:category_counts])
          @counts_valid = snapshot.fetch(:counts_valid, true)
        end
        @priors = keys.map { |key| Math.log((snapshot[:category_counts][key] || 0.1) / snapshot[:training_count]) }.freeze
        @totals = keys.map { |key| ((snapshot[:category_word_count][key] || 0) + snapshot[:vocab_size]).to_f }
        @tokenizer = tokenizer
        @min_word_length = snapshot[:min_word_length]
        @lock = Mutex.new
        @closed = false
      end

      # @rbs (Array[Symbol], Hash[Symbol, Integer]) -> Hash[String, Integer]
      def contract_category_counts(keys, counts)
        keys.to_h { |key| [key.to_s, counts[key] || 0] }.freeze
      end

      # @rbs (untyped) -> void
      def initialize_copy(_other)
        raise TypeError, 'Packed inference snapshots cannot be copied'
      end

      # @rbs (Integer) -> [Integer, Integer]
      def layout(size)
        width = packed_row_width(positive_row_width(size))
        span = [(size + width - 1) / width, 1].max
        raise ArgumentError, "Packed inference supports at most #{ROW_WIDTH * MAX_SPAN} categories" if span > MAX_SPAN

        [width, span]
      end

      # @rbs (Array[Symbol]) -> Hash[String, Float]
      def score_terms(words)
        ids = words.map { |word| @word_rows.fetch(word) { lazy_row(word) } }
        sums = sum_rows(ids)
        scores = @names.each_with_index.to_h { |name, column| [name, sums[column] + @priors[column]] }
        if Trustmark.enabled? && @category_counts && @counts_valid
          Contracts::Checker.new.check_bayes_scores(categories: @names, category_counts: @category_counts, scores: scores)
        end
        scores
      end

      # @rbs (Array[Hash[Symbol, Integer]], Integer, bool) -> void
      def initialize_rows(categories, vocab_size, lazy)
        @source_categories = nil
        if lazy
          prepare_lazy_rows(categories, vocab_size)
        else
          populate(categories, @totals)
        end
      end

      # Used only by the owning Bayes model while it holds its mutex.
      # Training hashes are not copied or scanned. Only queried known words
      # receive rows, bounded by the model's vocabulary size.
      # @rbs (Array[Hash[Symbol, Integer]], Integer) -> void
      def prepare_lazy_rows(categories, vocab_size)
        @source_categories = categories
        @word_rows = {}
        @rows = rows_class.new(columns: @width, max_rows: packed_row_capacity(vocab_size, @span))
        begin
          @unknown = append_weights(Array.new(categories.size, 0), @totals)
        rescue StandardError
          @rows.close
          raise
        end
      end

      # Do not retain unknown tokens: arbitrary user text must not grow the
      # cache beyond the vocabulary of the trained model.
      # @rbs (Symbol) -> Integer
      def lazy_row(word)
        categories = @source_categories
        return @unknown unless categories

        counts = categories.map { |category| category[word] || 0 }
        return @unknown if counts.all?(&:zero?)

        @word_rows[word] = append_weights(counts, @totals)
      end

      # @rbs (Array[Hash[Symbol, Integer]], Array[Float]) -> void
      def populate(categories, totals)
        words = categories.flat_map(&:keys).uniq
        @rows = rows_class.new(columns: @width, max_rows: packed_row_capacity(words.size, @span))
        begin
          # Intern identical count vectors once, then discard the temporary
          # interning hash. Only the word-to-row index and weights remain.
          distinct = {} #: Hash[Array[Integer], Integer]
          zeros = Array.new(categories.size, 0)
          @unknown = distinct[zeros] = append_weights(zeros, totals)
          index = {} #: Hash[Symbol, Integer]
          words.each do |word|
            counts = categories.map { |category| category[word] || 0 }
            index[word] = distinct[counts] ||= append_weights(counts, totals)
          end
          @word_rows = index.freeze
        rescue StandardError
          @rows.close
          raise
        end
      end

      # @rbs (Array[Integer], Array[Float]) -> Integer
      def append_weights(counts, totals)
        weights = counts.each_with_index.map { |count, column| Math.log((count + 1) / totals[column]) }
        raise ArgumentError, 'Packed inference requires finite log likelihoods' unless weights.all?(&:finite?)

        weights.concat(Array.new(packed_padding_count(weights.size, @width, @span), 0.0))
        first = nil #: Integer?
        weights.each_slice(@width) do |row|
          id = @rows.append(row)
          first ||= id
        end
        raise 'Packed arena returned no row' if first.nil?

        first
      end

      # @rbs (Array[Integer]) -> Array[Float]
      def sum_rows(ids)
        return @rows.sum_rows(ids, @span) if ids.size * @span <= MAX_BATCH_ROWS

        # Summing independent chunks changes the compensation sequence. Read
        # each vector once and use Ruby's original ordered sum for long inputs.
        cache = {} #: Hash[Integer, Array[Float]]
        vectors = ids.map { |id| cache[id] ||= @rows.gather_rows([id], @span) }
        Array.new(@names.size) { |column| vectors.sum { |vector| vector[column] } }
      end

      # @rbs () -> untyped
      def rows_class
        gem 'packed_arena', PACKED_ARENA_VERSION # steep:ignore
        require 'packed_arena'
        Object.const_get(:PackedArena, false).const_get(:FloatRows, false)
      rescue LoadError, NameError
        raise LoadError, 'Packed inference requires an optional gem. Add this line to your Gemfile: ' \
                         "gem 'packed_arena', '#{PACKED_ARENA_VERSION}'"
      end
    end
  end
end
