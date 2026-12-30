# rbs_inline: enabled

# Author::    Lucas Carlson  (mailto:lucas@rufy.com)
# Copyright:: Copyright (c) 2005 Lucas Carlson
# License::   LGPL

require 'json'
require 'mutex_m'
require_relative 'contracts'

module Classifier
  class Bayes # rubocop:disable Metrics/ClassLength
    extend Trustmark
    include Mutex_m
    include LockedSave
    include Streaming

    # @rbs @categories: Hash[Symbol, Hash[Symbol, Integer]]
    # @rbs @total_words: Integer
    # @rbs @category_counts: Hash[Symbol, Integer]
    # @rbs @category_word_count: Hash[Symbol, Integer]
    # @rbs @cached_training_count: Float?
    # @rbs @cached_vocab_size: Integer?
    # @rbs @dirty: bool
    # @rbs @storage: Storage::Base?
    # @rbs @min_word_length: Integer
    # @rbs @tokenizer: untyped
    # @rbs @packed_cache: PackedCache
    # @rbs @_mutex: Thread::Mutex

    attr_accessor :storage

    # The custom tokenizer, or nil for the built-in String#word_hash pipeline.
    attr_reader :tokenizer #: untyped

    # The class can be created with one or more categories, each of which will be
    # initialized and given a training method. E.g.,
    #      b = Classifier::Bayes.new 'Interesting', 'Uninteresting', 'Spam'
    #      b = Classifier::Bayes.new ['Interesting', 'Uninteresting', 'Spam']
    #      b = Classifier::Bayes.new 'Spam', min_word_length: 1
    #      b = Classifier::Bayes.new 'Spam', 'Ham', tokenizer: Classifier::Tokenizer::NGram.new(range: [1, 2])
    # A +tokenizer:+ replaces the built-in pipeline, and min_word_length is
    # then ignored (see Classifier::Tokenizer).
    # @rbs (*String | Symbol | Array[String | Symbol], ?min_word_length: Integer, ?tokenizer: untyped) -> void
    def initialize(*categories, min_word_length: Classifier.config.min_word_length, tokenizer: nil)
      super()
      @tokenizer = Tokenizer.validate!(tokenizer)
      @categories = {}
      categories.flatten.each { |category| @categories[category.prepare_category_name] = {} }
      @total_words = 0
      @category_counts = Hash.new(0)
      @category_word_count = Hash.new(0)
      @cached_training_count = nil
      @cached_vocab_size = nil
      @packed_cache = PackedCache.new
      @dirty = false
      @storage = nil
      @min_word_length = min_word_length
    end

    # Trains the classifier with text for a category.
    #
    #     b.train(spam: "Buy now!", ham: ["Hello", "Meeting tomorrow"])
    #     b.train(:spam, "legacy positional API")
    #
    # @rbs (?(String | Symbol)?, ?String?, **(String | Array[String])) -> void
    def train(category = nil, text = nil, **categories)
      return train_single(category, text) if category && text

      categories.each do |cat, texts|
        (texts.is_a?(Array) ? texts : [texts]).each { |t| train_single(cat, t) }
      end
    end

    # Removes training data. Be careful with this method.
    #
    #     b.untrain(spam: "Buy now!")
    #     b.untrain(:spam, "legacy positional API")
    #
    # @rbs (?(String | Symbol)?, ?String?, **(String | Array[String])) -> void
    def untrain(category = nil, text = nil, **categories)
      return untrain_single(category, text) if category && text

      categories.each do |cat, texts|
        (texts.is_a?(Array) ? texts : [texts]).each { |t| untrain_single(cat, t) }
      end
    end

    # Returns the scores in each category the provided +text+. E.g.,
    #    b.classifications "I hate bad words and you"
    #    =>  {"Uninteresting"=>-12.6997928013932, "Interesting"=>-18.4206807439524}
    # The largest of these scores (the one closest to 0) is the one picked out by #classify
    #
    # Raises NotFittedError when the classifier has at least one category and
    # no category has a training document: a new classifier, one emptied with
    # #untrain, or one reset with #remove_category and #add_category.
    #
    # @rbs (String) -> Hash[String, Float]
    def classifications(text)
      words = tokenize(text).keys
      synchronize do
        raise NotFittedError, UNTRAINED_MESSAGE if untrained?

        packed = packed_scorer
        scores = if packed
                   packed_scores(packed, words)
                 else
                   ruby_scores(words)
                 end
        check_bayes_scores(scores) if Trustmark.enabled?
        scores
      end
    end

    # Returns the classification of the provided +text+, which is one of the
    # categories given in the initializer. E.g.,
    #    b.classify "I hate bad words and you"
    #    =>  'Uninteresting'
    #
    # Raises NotFittedError as #classifications does.
    #
    # @rbs (String) -> String
    def classify(text)
      Bayes.best_label(classifications(text))
    end

    # Classifies many texts and returns the labels #classify returns, one per
    # text, in input order.
    #
    #    b.classify_batch(texts)                 # same as texts.map { |t| b.classify(t) }
    #    b.classify_batch(texts, parallel: true) # spreads the batch across Ractors
    #
    # +parallel: false+ (the default) never creates a Ractor. +parallel: true+
    # uses Ractors on Ruby 3.3 and newer, for batches of at least
    # Classifier::ParallelBatch::MIN_PARALLEL_BATCH texts. On Ruby 4.0 and
    # newer, a tokenizer that is Ractor-shareable and works in a Ractor runs
    # in the workers (full parallel). On Ruby 3.3 and 3.4, and for the
    # built-in pipeline and other tokenizers, the calling Ractor tokenizes
    # while the workers score (hybrid), so no Regexp runs in a worker there. Anything else, including a
    # Ruby without a usable Ractor, runs serially. Every path returns the same
    # labels as #classify, and errors are raised in the caller as #classify
    # raises them. +workers:+ caps the number of Ractors; the default is the
    # processor count, at most Classifier::ParallelBatch::MAX_DEFAULT_WORKERS.
    #
    # Workers score a frozen copy of the model taken when the call starts, so
    # training during the call does not change its result. Workers never
    # build, load, or restore a model or tokenizer, and never read
    # Classifier.config. Ruby prints a one-time "Ractor is experimental"
    # warning the first time a Ractor starts in a process.
    #
    # @rbs (Array[String], ?parallel: bool, ?workers: Integer?) -> Array[String]
    def classify_batch(texts, parallel: false, workers: nil)
      ParallelBatch.classify(texts, parallel: parallel, workers: workers, scorer: Bayes, tokenizer: @tokenizer,
                                    snapshot: -> { batch_snapshot }) { |text| classify(text) }
    end

    # Create an independent, read-only inference snapshot. Normal Bayes
    # classification already uses a lazily cached packed scorer.
    # @rbs () -> PackedInference
    def packed_inference
      unless SCORING_METHODS.all? { |name| method(name).owner == Bayes }
        raise ArgumentError, 'Packed inference cannot replace overridden Bayes scoring methods'
      end

      state, token_data = synchronize do
        raise NotFittedError, UNTRAINED_MESSAGE if untrained?

        [scoring_snapshot, @tokenizer && Tokenizer.dump(@tokenizer)]
      end
      PackedInference.new(state, Tokenizer.load(token_data))
    end

    class << self
      # Scores +words+ against each category: the log of the prior plus the
      # Laplace-smoothed log likelihood of each word. #classifications and
      # the classify_batch workers both score with this method.
      # @rbs (Array[Symbol], Hash[Symbol, Hash[Symbol, Integer]], Hash[Symbol, Integer], Hash[Symbol, Integer],
      #       Integer, Float) -> Hash[String, Float]
      def score_words(words, categories, category_word_count, category_counts, vocab_size, training_count) # rubocop:disable Metrics/ParameterLists
        categories.to_h do |category, category_words|
          smoothed_total = ((category_word_count[category] || 0) + vocab_size).to_f

          # Laplace smoothing: P(word|category) = (count + α) / (total + α * V)
          word_score = words.sum { |w| Math.log(((category_words[w] || 0) + 1) / smoothed_total) }
          prior_score = Math.log((category_counts[category] || 0.1) / training_count)

          [category.to_s, word_score + prior_score] #: [String, Float]
        end
      end

      # The best category in +scores+; ties go to the first.
      # @rbs (Hash[String, Float]) -> String
      def best_label(scores)
        best = scores.min_by { |a| -a[1] }
        raise StandardError, 'No classifications available' unless best

        best.first.to_s
      end

      # The label for one document's term counts, scored against a snapshot
      # from #batch_snapshot. Used by classify_batch workers.
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, Integer]) -> String
      def batch_label(snapshot, term_counts)
        best_label(score_words(term_counts.keys, snapshot[:categories], snapshot[:category_word_count],
                               snapshot[:category_counts], snapshot[:vocab_size], snapshot[:training_count]))
      end
    end

    # Returns a hash representation of the classifier state.
    # This can be converted to JSON or used directly.
    #
    # @rbs (?untyped) -> untyped
    def as_json(_options = nil)
      synchronize { as_json_unlocked }
    end

    # The hash #as_json returns, built without taking the lock.
    # @rbs () -> untyped
    def as_json_unlocked
      {
        version: 1,
        type: 'bayes',
        categories: @categories.transform_keys(&:to_s).transform_values { |v| v.transform_keys(&:to_s) },
        total_words: @total_words,
        category_counts: @category_counts.transform_keys(&:to_s),
        category_word_count: @category_word_count.transform_keys(&:to_s),
        min_word_length: @min_word_length
      }.tap { |data| data[:tokenizer] = Tokenizer.dump(@tokenizer) if @tokenizer }
    end
    private :as_json_unlocked

    # Serializes the classifier state to a JSON string.
    # This can be saved to a file and later loaded with Bayes.from_json.
    #
    # @rbs (?untyped) -> String
    def to_json(_options = nil)
      as_json.to_json
    end

    # Loads a classifier from a JSON string or a Hash created by #to_json or #as_json.
    #
    # @rbs (String | Hash[String, untyped]) -> Bayes
    def self.from_json(json)
      data = json.is_a?(String) ? JSON.parse(json) : json
      raise ArgumentError, "Invalid classifier type: #{data['type']}" unless data['type'] == 'bayes'

      instance = allocate
      instance.send(:mu_initialize)
      instance.storage = nil
      instance.send(:restore_state, data)
      instance
    end

    # Saves the classifier to the configured storage.
    # Raises ArgumentError if no storage is configured.
    #
    # @rbs () -> void
    def save
      raise ArgumentError, 'No storage configured. Use save_to_file(path) or set storage=' unless storage

      write_snapshot { |json| storage.write(json) }
    end

    # Saves the classifier state to a file (legacy API).
    #
    # @rbs (String) -> Integer
    def save_to_file(path)
      write_snapshot { |json| File.write(path, json) }
    end

    # Reloads the classifier from the configured storage.
    # Raises UnsavedChangesError if there are unsaved changes.
    # Use reload! to force reload and discard changes.
    #
    # @rbs () -> self
    def reload
      raise ArgumentError, 'No storage configured' unless storage
      raise UnsavedChangesError, 'Unsaved changes would be lost. Call save first or use reload!' if dirty?

      data = storage.read
      raise StorageError, 'No saved state found' unless data

      restore_from_json(data, reject_dirty: true)
      self
    end

    # Force reloads the classifier from storage, discarding any unsaved changes.
    #
    # @rbs () -> self
    def reload!
      raise ArgumentError, 'No storage configured' unless storage

      data = storage.read
      raise StorageError, 'No saved state found' unless data

      restore_from_json(data)
      self
    end

    # Returns true if there are unsaved changes.
    #
    # @rbs () -> bool
    def dirty?
      @dirty || saving?
    end

    # Loads a classifier from the configured storage.
    # The storage is set on the returned instance.
    #
    # @rbs (storage: Storage::Base) -> Bayes
    def self.load(storage:)
      data = storage.read
      raise StorageError, 'No saved state found' unless data

      instance = from_json(data)
      instance.storage = storage
      instance
    end

    # Loads a classifier from a file (legacy API).
    #
    # @rbs (String) -> Bayes
    def self.load_from_file(path)
      from_json(File.read(path))
    end

    #
    # Provides training and untraining methods for the categories specified in Bayes#new
    # For example:
    #     b = Classifier::Bayes.new 'This', 'That', 'the_other'
    #     b.train_this "This text"
    #     b.train_that "That text"
    #     b.untrain_that "That text"
    #     b.train_the_other "The other text"
    def method_missing(name, *args)
      return super unless name.to_s =~ /(un)?train_(\w+)/

      category = name.to_s.gsub(/(un)?train_(\w+)/, '\2').prepare_category_name
      raise StandardError, "No such category: #{category}" unless @categories.key?(category)

      method = name.to_s.start_with?('untrain_') ? :untrain : :train
      args.each { |text| send(method, category, text) }
    end

    # @rbs (Symbol, ?bool) -> bool
    def respond_to_missing?(name, include_private = false)
      !!(name.to_s =~ /(un)?train_(\w+)/) || super
    end

    # Provides a list of category names
    # For example:
    #     b.categories
    #     =>   ['This', 'That', 'the_other']
    #
    # @rbs () -> Array[String]
    def categories
      synchronize { @categories.keys.collect(&:to_s) }
    end

    # Allows you to add categories to the classifier.
    # For example:
    #     b.add_category "Not spam"
    #
    # If the category already exists after name normalization, this is a
    # no-op: existing word counts and totals are left unchanged.
    #
    # WARNING: Adding categories to a trained classifier will
    # result in an undertrained category that will tend to match
    # more criteria than the trained selective categories. In short,
    # try to initialize your categories at initialization.
    #
    # @rbs (String | Symbol) -> Hash[Symbol, Integer]
    def add_category(category)
      synchronize do
        name = category.prepare_category_name
        before = Trustmark.enabled? ? bayes_category_before_snapshot(:add, name) : nil
        # This legacy API returns the actual mutable count hash. External
        # mutations cannot invalidate a precomputed scorer, so use Ruby for
        # this model until its state is replaced.
        @packed_cache.disable
        result = if @categories.key?(name)
                   @categories[name]
                 else
                   invalidate_caches
                   @dirty = true
                   @categories[name] = {}
                 end
        check_bayes_category_transition(before, nil) if before
        result
      end
    end

    alias append_category add_category

    # Custom marshal serialization to exclude mutex state
    # @rbs () -> Array[untyped]
    def marshal_dump
      data = [@categories, @total_words, @category_counts, @category_word_count, @dirty,
              @min_word_length]
      data << @tokenizer if @tokenizer
      data
    end

    # Custom marshal deserialization to recreate mutex
    # @rbs (Array[untyped]) -> void
    def marshal_load(data)
      mu_initialize
      @categories, @total_words, @category_counts, @category_word_count, @dirty,
        @min_word_length = data
      @min_word_length ||= Classifier.config.min_word_length
      @tokenizer = data[6]
      @cached_training_count = nil
      @cached_vocab_size = nil
      @packed_cache = PackedCache.new
      @storage = nil
    end

    # Allows you to remove categories from the classifier.
    # For example:
    #     b.remove_category "Spam"
    #
    # WARNING: Removing categories from a trained classifier will
    # result in the loss of all training data for that category.
    # Make sure you really want to do this before calling this method.
    #
    # @rbs (String | Symbol) -> void
    def remove_category(category)
      category = category.prepare_category_name
      synchronize do
        raise StandardError, "No such category: #{category}" unless @categories.key?(category)

        before = Trustmark.enabled? ? bayes_category_before_snapshot(:remove, category) : nil
        invalidate_caches
        @dirty = true
        @total_words -= @category_word_count[category].to_i

        @categories.delete(category)
        @category_counts.delete(category)
        deleted_word_count = @category_word_count.delete(category)
        check_bayes_category_transition(before, deleted_word_count) if before
        deleted_word_count
      end
    end

    # Trains the classifier from an IO stream.
    # Each line in the stream is treated as a separate document.
    # This is memory-efficient for large corpora.
    #
    # @example Train from a file
    #   classifier.train_from_stream(:spam, File.open('spam_corpus.txt'))
    #
    # @example With progress tracking
    #   classifier.train_from_stream(:spam, io, batch_size: 500) do |progress|
    #     puts "#{progress.completed} documents processed"
    #   end
    #
    # @rbs (?(String | Symbol | nil), ?IO?, ?batch_size: Integer, **IO) { (Streaming::Progress) -> void } -> void
    def train_from_stream(category = nil, io = nil, batch_size: Streaming::DEFAULT_BATCH_SIZE, **categories, &)
      raise ArgumentError, 'Provide either (category, io) or keyword category: io pairs' if category.nil? && io.nil? && categories.empty?
      raise ArgumentError, 'Provide both category and io, or use keyword arguments' if [category, io].one?(&:nil?)

      pairs = category && io ? { category => io } : categories
      pairs.each do |cat, stream|
        stream_train_category(cat, stream, batch_size: batch_size, &)
      end
    end

    # Trains the classifier with an array of documents in batches.
    # Reduces lock contention by processing multiple documents per synchronize call.
    #
    # @example Positional style
    #   classifier.train_batch(:spam, documents, batch_size: 100)
    #
    # @example Keyword style
    #   classifier.train_batch(spam: documents, ham: other_docs, batch_size: 100)
    #
    # @example With progress tracking
    #   classifier.train_batch(:spam, documents, batch_size: 100) do |progress|
    #     puts "#{progress.percent}% complete"
    #   end
    #
    # @rbs (?(String | Symbol)?, ?Array[String]?, ?batch_size: Integer, **Array[String]) { (Streaming::Progress) -> void } -> void
    def train_batch(category = nil, documents = nil, batch_size: Streaming::DEFAULT_BATCH_SIZE, **categories, &block)
      if category && documents
        train_batch_for_category(category, documents, batch_size: batch_size, &block)
      else
        categories.each do |cat, docs|
          train_batch_for_category(cat, Array(docs), batch_size: batch_size, &block)
        end
      end
    end

    # Loads a classifier from a checkpoint.
    #
    # @rbs (storage: Storage::Base, checkpoint_id: String) -> Bayes
    def self.load_checkpoint(storage:, checkpoint_id:)
      raise ArgumentError, 'Storage must be File storage for checkpoints' unless storage.is_a?(Storage::File)

      dir = File.dirname(storage.path)
      base = File.basename(storage.path, '.*')
      ext = File.extname(storage.path)
      checkpoint_path = File.join(dir, "#{base}_checkpoint_#{checkpoint_id}#{ext}")

      checkpoint_storage = Storage::File.new(path: checkpoint_path)
      instance = load(storage: checkpoint_storage)
      instance.storage = storage
      instance
    end

    private

    # Trains from an IO stream with a single category.
    # @rbs (String | Symbol, IO, batch_size: Integer) { (Streaming::Progress) -> void } -> void
    def stream_train_category(category, io, batch_size:)
      category = category.prepare_category_name
      raise ArgumentError, "No such category: #{category}" unless @categories.key?(category)
      raise ArgumentError, 'Stream must respond to #each_line' unless io.respond_to?(:each_line)

      reader = Streaming::LineReader.new(io, batch_size: batch_size)
      total = reader.estimate_line_count
      progress = Streaming::Progress.new(total: total)

      reader.each_batch do |batch|
        train_batch_internal(category, batch)
        progress.completed += batch.size
        progress.current_batch += 1
        yield progress if block_given?
      end
    end

    # Trains a batch of documents for a single category.
    # @rbs (String | Symbol, Array[String], ?batch_size: Integer) { (Streaming::Progress) -> void } -> void
    def train_batch_for_category(category, documents, batch_size: Streaming::DEFAULT_BATCH_SIZE)
      category = category.prepare_category_name
      raise StandardError, "No such category: #{category}" unless @categories.key?(category)

      progress = Streaming::Progress.new(total: documents.size)

      documents.each_slice(batch_size) do |batch|
        train_batch_internal(category, batch)
        progress.completed += batch.size
        progress.current_batch += 1
        yield progress if block_given?
      end
    end

    # Internal method to train a batch of documents.
    # Uses a single synchronize block for the entire batch.
    # @rbs (Symbol, Array[String]) -> void
    def train_batch_internal(category, batch)
      synchronize do
        # Checked again under the lock: #remove_category can run between batches.
        raise ArgumentError, "No such category: #{category}" unless @categories.key?(category)

        before = Trustmark.enabled? ? bayes_train_before_snapshot(category, batch.size) : nil
        words_added = 0
        batch.each_with_index do |text, index|
          word_hash = tokenize(text)
          updated_count = increment_document_count(@category_counts[category])
          if index.zero?
            invalidate_caches
            @dirty = true
          end
          @category_counts[category] = updated_count
          words_added += accumulate_word_hash(category, word_hash)
        end
        check_bayes_train_transition(before, category, words_added) if before
        batch
      end
    end

    # Core training logic for a single category and text.
    # @rbs (String | Symbol, String) -> void
    def train_single(category, text)
      category = category.prepare_category_name
      word_hash = tokenize(text)
      synchronize do
        raise ArgumentError, "No such category: #{category}" unless @categories.key?(category)

        before = Trustmark.enabled? ? bayes_train_before_snapshot(category, 1) : nil
        updated_count = increment_document_count(@category_counts[category])
        invalidate_caches
        @dirty = true
        @category_counts[category] = updated_count
        words_added = accumulate_word_hash(category, word_hash)
        check_bayes_train_transition(before, category, words_added) if before
        word_hash
      end
    end

    # Core untraining logic for a single category and text.
    # @rbs (String | Symbol, String) -> void
    def untrain_single(category, text)
      category = category.prepare_category_name
      word_hash = tokenize(text)
      synchronize do
        raise ArgumentError, "No such category: #{category}" unless @categories.key?(category)

        before = Trustmark.enabled? ? bayes_untrain_before_snapshot(category, word_hash) : nil
        prior_count = @category_counts[category]
        updated_count = decrement_document_count(prior_count)
        category_words = @categories.fetch(category)
        prepare_word_removals(category_words, word_hash) if Trustmark.enabled?
        invalidate_caches
        @dirty = true
        @category_counts[category] = updated_count if updated_count != prior_count
        removal_result = apply_word_removals(category, category_words, word_hash)
        check_bayes_untrain_transition(before, category, word_hash) if before
        removal_result
      end
    end

    # @rbs (Symbol, Hash[Symbol, Integer]) -> Integer
    def accumulate_word_hash(category, word_hash)
      added = 0
      word_hash.each do |word, count|
        @categories[category][word] ||= 0
        @categories[category][word] += count
        @total_words += count
        @category_word_count[category] += count
        added += count
      end
      added
    end

    # Apply either the normal requested removals or the development preflight plan.
    # @rbs (Symbol, Hash[Symbol, Integer], Hash[Symbol, Integer]) -> void
    def apply_word_removals(category, category_words, word_hash)
      word_hash.each do |word, requested|
        next unless @total_words >= 0

        original = category_words[word] || 0
        removed = requested > original ? removable_word_count(original, requested) : requested
        remaining = original - removed
        if remaining.positive?
          category_words[word] = remaining
        else
          category_words.delete(word)
        end
        @category_word_count[category] = decrement_word_total(@category_word_count[category], removed)
        @total_words -= removed
      end
    end

    # Snapshot of the whole-model count fields for runtime checks.
    # @rbs () -> Hash[Symbol, untyped]
    def counts_contract_state
      {
        categories: @categories,
        category_counts: @category_counts,
        category_word_count: @category_word_count,
        total_words: @total_words
      }
    end

    # Snapshot of Bayes log-probability scores and the category counts that the
    # score contract needs to recognize zero-document categories.
    # @rbs (Hash[String, Float]) -> Hash[Symbol, untyped]
    def score_contract_state(scores)
      {
        scores: scores,
        categories: @categories,
        category_counts: @category_counts
      }
    end

    # Whether the current counts satisfy the whole-model count contract before
    # a transition starts. Legacy inconsistent models skip the new check.
    # @rbs () -> bool
    def counts_contract_valid?
      Contracts::Checker.new.bayes_counts_valid?(counts_contract_state)
    end

    # @rbs (Symbol, Integer) -> Hash[Symbol, untyped]?
    def bayes_train_before_snapshot(category, docs_added)
      return nil unless counts_contract_valid?

      {
        category: category,
        docs_added: docs_added,
        category_docs: @category_counts[category],
        category_words: @category_word_count[category],
        total_words: @total_words,
        dirty: @dirty
      }
    end

    # @rbs (Hash[Symbol, untyped], Symbol, Integer) -> void
    def check_bayes_train_transition(before, category, words_added)
      before_frozen = before.merge(words_added: words_added).freeze
      after = {
        category: category,
        category_docs: @category_counts[category],
        category_words: @category_word_count[category],
        total_words: @total_words,
        dirty: @dirty,
        caches_invalidated: caches_invalidated?,
        counts_state: counts_contract_state
      }.freeze
      Contracts::BayesTransitionChecker.new.check_train_transition(before_frozen, after)
      nil
    end

    # @rbs (Symbol, Hash[Symbol, Integer]) -> Hash[Symbol, untyped]?
    def bayes_untrain_before_snapshot(category, word_hash)
      return nil unless counts_contract_valid?

      {
        category: category,
        category_docs: @category_counts[category],
        category_words: @category_word_count[category],
        total_words: @total_words,
        requested_words: word_hash.values.sum
      }.freeze
    end

    # @rbs (Hash[Symbol, untyped], Symbol, Hash[Symbol, Integer]) -> void
    def check_bayes_untrain_transition(before, category, word_hash)
      words = @categories[category]
      pruned = word_hash.keys.all? { |word| !words.key?(word) || words[word].positive? }
      after = {
        category: category,
        category_docs: @category_counts[category],
        category_words: @category_word_count[category],
        total_words: @total_words,
        dirty: @dirty,
        caches_invalidated: caches_invalidated?,
        zero_words_pruned: pruned,
        counts_state: counts_contract_state
      }.freeze
      Contracts::BayesTransitionChecker.new.check_untrain_transition(before, after)
      nil
    end

    # @rbs (Symbol, Symbol) -> Hash[Symbol, untyped]?
    def bayes_category_before_snapshot(action, category)
      return nil unless counts_contract_valid?

      {
        action: action,
        category: category,
        existed: @categories.key?(category),
        categories: @categories.keys.dup.freeze,
        total_words: @total_words,
        removed_category_words: @category_word_count[category].to_i,
        dirty: @dirty
      }.freeze
    end

    # @rbs (Hash[Symbol, untyped], Integer?) -> void
    def check_bayes_category_transition(before, deleted_word_count)
      after = {
        categories: @categories.keys.dup.freeze,
        total_words: @total_words,
        deleted_word_count: deleted_word_count,
        dirty: @dirty,
        caches_invalidated: caches_invalidated?,
        packed_disabled: @packed_cache.disabled?,
        counts_state: counts_contract_state
      }.freeze
      Contracts::BayesTransitionChecker.new.check_category_transition(before, after)
      nil
    end

    # @rbs () -> bool
    def caches_invalidated?
      @cached_training_count.nil? && @cached_vocab_size.nil? && @packed_cache.scorer.nil? && !@packed_cache.seen?
    end

    # Run the Bayes score check after scoring, skipping it for legacy models
    # whose counts are already inconsistent so old behavior is preserved.
    # @rbs (Hash[String, Float]) -> void
    def check_bayes_scores(scores)
      checker = Contracts::Checker.new
      return unless checker.bayes_counts_valid?(counts_contract_state)

      checker.check_bayes_scores(score_contract_state(scores))
      nil
    end

    # Tokenization returns a fresh local hash. Check all excess-removal contracts
    # before changing the model or invalidating caches, reusing the hash as the
    # development-mode removal plan. Simulate the existing total guard for inconsistent legacy data.
    # @rbs (Hash[Symbol, Integer], Hash[Symbol, Integer]) -> void
    def prepare_word_removals(category_words, word_hash)
      total = @total_words
      word_hash.each do |word, requested|
        break unless total >= 0

        original = category_words[word] || 0
        removed = requested > original ? removable_word_count(original, requested) : requested
        word_hash[word] = removed if removed != requested
        total -= removed
      end
    end

    # Trustmark's Z3 subset models integer comparisons, not predicate-method calls.
    # rubocop:disable Style/NumericPredicate
    # A pure count transition shared by single and batch training under the lock.
    contract do
      inputs count: Integer
      returns Integer
      ensures { |count, result| result == count + 1 }
      ensures { |count, result| result > count }
      ensures { |count, result| count < 0 || result > 0 }
      pure
    end
    # @rbs (Integer) -> Integer
    def increment_document_count(count)
      count + 1
    end

    # A pure count transition called by untrain_single under the existing lock.
    # For legacy negative integer counts, preserve the old do-nothing behavior;
    # a valid nonnegative count cannot become negative.
    contract do
      inputs count: Integer
      returns Integer
      ensures { |count, result| count < 0 || result >= 0 }
      ensures { |count, result| (count > 0 && result == count - 1) || (count <= 0 && result == count) }
      pure
    end
    # @rbs (Integer) -> Integer
    def decrement_document_count(count)
      if count > 0
        count - 1
      else
        count
      end
    end

    # Trustmark's Z3 subset does not translate between?, positive?, or Array#min/max.
    # rubocop:disable Style/ComparableBetween, Style/MinMaxComparison
    # The amount removed from the word, category and global totals must be
    # capped at the stored occurrence count. Negative legacy integers retain
    # the previous exact minimum semantics; valid counts have bounded removal.
    contract do
      inputs original: Integer, requested: Integer
      returns Integer
      ensures do |original, requested, result|
        (original <= requested && result == original) || (original > requested && result == requested)
      end
      ensures do |original, requested, result|
        original < 0 || requested < 0 || (result >= 0 && result <= original && result <= requested)
      end
      pure
    end
    # @rbs (Integer, Integer) -> Integer
    def removable_word_count(original, requested)
      if original <= requested
        original
      else
        requested
      end
    end

    # Reduces a category word total by removed when enough count is stored;
    # preserves valid nonnegative totals without dipping below zero.
    contract do
      inputs current: Integer, removed: Integer
      returns Integer
      ensures do |current, removed, result|
        (current >= removed && result == current - removed) || (current < removed && result == current)
      end
      ensures do |current, removed, result|
        current < 0 || removed < 0 || (result >= 0 && result <= current)
      end
      pure
    end
    # @rbs (Integer, Integer) -> Integer
    def decrement_word_total(current, removed)
      if current >= removed
        current - removed
      else
        current
      end
    end

    # Guarantees a strictly positive vocabulary size for Laplace smoothing
    # denominators so smoothing never divides by zero on an empty model.
    contract do
      inputs unique_words: Integer
      returns Integer
      ensures { |_unique_words, result| result >= 1 }
      ensures { |unique_words, result| result >= unique_words }
      ensures do |unique_words, result|
        (unique_words >= 1 && result == unique_words) || (unique_words < 1 && result == 1)
      end
      pure
    end
    # @rbs (Integer) -> Integer
    def effective_vocab_size(unique_words)
      if unique_words > 0
        unique_words
      else
        1
      end
    end

    # rubocop:enable Style/ComparableBetween, Style/MinMaxComparison
    # rubocop:enable Style/NumericPredicate

    # Restores classifier state from a JSON string (used by reload)
    # @rbs (String, ?reject_dirty: bool) -> void
    def restore_from_json(json, reject_dirty: false)
      data = JSON.parse(json)
      raise ArgumentError, "Invalid classifier type: #{data['type']}" unless data['type'] == 'bayes'

      synchronize do
        raise UnsavedChangesError, 'Unsaved changes would be lost. Call save first or use reload!' if reject_dirty && dirty?

        restore_state(data)
      end
    end

    # Term counts of +text+: String#word_hash, or the custom tokenizer's terms.
    # @rbs (String) -> Hash[Symbol, Integer]
    def tokenize(text)
      @tokenizer ? Tokenizer.term_counts(@tokenizer, text) : text.word_hash(@min_word_length)
    end

    # Internal cache is shared by shallow copies, which also share mutable
    # training hashes. Disable packed inference for both when copied.
    class PackedCache
      # @rbs @scorer: PackedInference | bool | nil
      # @rbs @disabled: bool
      # @rbs @seen: bool

      attr_accessor :scorer #: PackedInference | bool | nil

      # @rbs () -> void
      def initialize
        @scorer = nil
        @disabled = false
        @seen = false
      end

      # @rbs () -> bool
      def disabled?
        @disabled
      end

      # Delay allocation until the model is used for more than one scoring call.
      # @rbs () -> bool
      def reused?
        seen = @seen
        @seen = true
        seen
      end

      # @rbs () -> bool
      def seen?
        @seen
      end

      # @rbs () -> void
      def invalidate
        scorer = @scorer
        scorer.close if scorer.is_a?(PackedInference)
        @scorer = nil
        @seen = false
      end

      # @rbs () -> void
      def disable
        invalidate
        @disabled = true
      end
    end
    private_constant :PackedCache

    # @rbs (untyped) -> void
    def initialize_copy(_other)
      super
      return @packed_cache.disable if @_mutex.owned?

      synchronize { @packed_cache.disable }
    end

    # Built and read only under the Bayes mutex. Tokenization remains on the
    # live model, even for custom tokenizers that cannot be serialized.
    # @rbs () -> PackedInference?
    def packed_scorer
      return nil if @packed_cache.disabled? || @categories.empty? || @categories.size > 256
      return nil unless Ractor.current == Ractor.main
      return nil unless SCORING_METHODS.all? { |name| method(name).owner == Bayes }

      return nil unless @packed_cache.reused?

      @packed_cache.scorer = build_packed_scorer if @packed_cache.scorer.nil?
      scorer = @packed_cache.scorer
      scorer.is_a?(PackedInference) ? scorer : nil
    end

    # @rbs () -> (PackedInference | bool)
    def build_packed_scorer
      PackedInference.new(scoring_snapshot(copy: false), nil, lazy: true)
    rescue LoadError
      @packed_cache.disable
      false
    rescue ArgumentError, RangeError, Math::DomainError
      # The Ruby scorer still supports models outside the native arena's
      # bounds and preserves the original errors for unusual model data.
      false
    end

    # @rbs (PackedInference, Array[Symbol]) -> Hash[String, Float]
    def packed_scores(scorer, words)
      scorer.classifications_for_words(words)
    rescue ArgumentError, RangeError, Math::DomainError
      @packed_cache.invalidate
      @packed_cache.scorer = false
      ruby_scores(words)
    end

    # @rbs (Array[Symbol]) -> Hash[String, Float]
    def ruby_scores(words)
      Bayes.score_words(words, @categories, @category_word_count, @category_counts, cached_vocab_size, cached_training_count)
    end

    # The methods #classify calls. A subclass that overrides any of them runs
    # classify_batch serially, since workers score with Bayes's own.
    SCORING_METHODS = %i[classify classifications tokenize untrained? cached_training_count cached_vocab_size].freeze
    private_constant :SCORING_METHODS

    UNTRAINED_MESSAGE = 'Bayes classifier has no training data. Train at least one document.'.freeze
    private_constant :UNTRAINED_MESSAGE

    # True when categories exist but none holds a training document.
    # @rbs () -> bool
    def untrained?
      !@categories.empty? && !cached_training_count.positive?
    end

    # A copy of the state #classifications reads, for classify_batch workers,
    # or nil when the batch must run serially: the classifier is untrained
    # (so the serial path raises NotFittedError before any Ractor starts),
    # or a subclass changes how texts are tokenized or scored.
    # @rbs () -> Hash[Symbol, untyped]?
    def batch_snapshot
      return nil unless SCORING_METHODS.all? { |name| method(name).owner == Bayes }

      synchronize do
        next nil if untrained?

        scoring_snapshot
      end
    end

    # @rbs (?copy: bool) -> Hash[Symbol, untyped]
    def scoring_snapshot(copy: true)
      snapshot = {
        categories: copy ? @categories.transform_values(&:dup) : @categories,
        category_word_count: @category_word_count.dup,
        category_counts: @category_counts.dup,
        vocab_size: cached_vocab_size,
        training_count: cached_training_count,
        min_word_length: @min_word_length
      } #: Hash[Symbol, untyped]
      snapshot[:counts_valid] = counts_contract_valid? if Trustmark.enabled?
      snapshot
    end

    # Restores classifier state from a hash (used by from_json)
    # @rbs (Hash[String, untyped]) -> void
    def restore_state(data)
      @tokenizer = Tokenizer.load(data['tokenizer']) # first, so a bad tokenizer changes nothing
      reset_packed_cache
      @categories = {} #: Hash[Symbol, Hash[Symbol, Integer]]
      @total_words = data['total_words']
      @category_counts = Hash.new(0) #: Hash[Symbol, Integer]
      @category_word_count = Hash.new(0) #: Hash[Symbol, Integer]
      @cached_training_count = nil
      @cached_vocab_size = nil
      @dirty = false
      @min_word_length = data['min_word_length'] || Classifier.config.min_word_length

      data['categories'].each do |cat_name, words|
        @categories[cat_name.to_sym] = words.transform_keys(&:to_sym)
      end

      data['category_counts'].each do |cat_name, count|
        @category_counts[cat_name.to_sym] = count
      end

      data['category_word_count'].each do |cat_name, count|
        @category_word_count[cat_name.to_sym] = count
      end
    end

    # @rbs () -> void
    def reset_packed_cache
      @packed_cache&.invalidate
      @packed_cache = PackedCache.new
    end

    # @rbs () -> void
    def invalidate_caches
      @cached_training_count = nil
      @cached_vocab_size = nil
      @packed_cache.invalidate
    end

    # @rbs () -> Float
    def cached_training_count
      @cached_training_count ||= @category_counts.values.sum.to_f
    end

    # @rbs () -> Integer
    def cached_vocab_size
      @cached_vocab_size ||= effective_vocab_size(@categories.values.flat_map(&:keys).uniq.size)
    end
  end
end

require_relative 'bayes/packed_inference'
