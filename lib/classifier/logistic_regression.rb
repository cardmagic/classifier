# rbs_inline: enabled

# Author::    Lucas Carlson  (mailto:lucas@rufy.com)
# Copyright:: Copyright (c) 2024 Lucas Carlson
# License::   LGPL

require 'json'
require 'mutex_m'
require_relative 'contracts'

module Classifier
  # Logistic Regression (MaxEnt) classifier using Stochastic Gradient Descent.
  # Often provides better accuracy than Naive Bayes while remaining fast and interpretable.
  #
  # Example:
  #   classifier = Classifier::LogisticRegression.new(:spam, :ham)
  #   classifier.train(spam: ["Buy now!", "Free money!!!"])
  #   classifier.train(ham: ["Meeting tomorrow", "Project update"])
  #   classifier.classify("Claim your prize!") # => "Spam"
  #   classifier.probabilities("Claim your prize!") # => {"Spam" => 0.92, "Ham" => 0.08}
  #
  class LogisticRegression # rubocop:disable Metrics/ClassLength
    include Mutex_m
    include LockedSave
    include Streaming

    # @rbs @categories: Array[Symbol]
    # @rbs @weights: Hash[Symbol, Hash[Symbol, Float]]
    # @rbs @bias: Hash[Symbol, Float]
    # @rbs @vocabulary: Hash[Symbol, bool]
    # @rbs @training_data: Array[{category: Symbol, features: Hash[Symbol, Integer]}]
    # @rbs @learning_rate: Float
    # @rbs @regularization: Float
    # @rbs @max_iterations: Integer
    # @rbs @tolerance: Float
    # @rbs @fitted: bool
    # @rbs @dirty: bool
    # @rbs @storage: Storage::Base?
    # @rbs @min_word_length: Integer
    # @rbs @feature_scaling: Symbol
    # @rbs @tokenizer: untyped

    attr_accessor :storage

    # The custom tokenizer, or nil for the built-in String#word_hash pipeline.
    attr_reader :tokenizer #: untyped

    DEFAULT_LEARNING_RATE = 0.1
    DEFAULT_REGULARIZATION = 0.01
    DEFAULT_MAX_ITERATIONS = 100
    DEFAULT_TOLERANCE = 1e-4
    DEFAULT_FEATURE_SCALING = :log_normalized
    FEATURE_SCALINGS = %i[log_normalized counts].freeze

    # How word counts become feature values: :log_normalized or :counts.
    attr_reader :feature_scaling #: Symbol

    # Creates a new Logistic Regression classifier with the specified categories.
    #
    #   classifier = Classifier::LogisticRegression.new(:spam, :ham)
    #   classifier = Classifier::LogisticRegression.new('Positive', 'Negative', 'Neutral')
    #   classifier = Classifier::LogisticRegression.new(['Positive', 'Negative', 'Neutral'])
    #
    # Options:
    # - learning_rate: Step size for gradient descent (default: 0.1)
    # - regularization: L2 regularization strength (default: 0.01)
    # - max_iterations: Maximum training iterations (default: 100)
    # - tolerance: Convergence threshold (default: 1e-4)
    # - min_word_length: Minimum word length filter in tokenization
    # - feature_scaling: :log_normalized (default) turns each document into
    #   log(1 + count) values scaled to length 1. :counts uses raw word
    #   counts, as classifier 2.7.2 did.
    # - tokenizer: an object that responds to tokenize(text), such as
    #   Classifier::Tokenizer::NGram.new(range: [1, 2]). It replaces the
    #   built-in pipeline, and min_word_length is then ignored.
    #
    # @rbs (*String | Symbol | Array[String | Symbol], ?learning_rate: Float, ?regularization: Float,
    #       ?max_iterations: Integer, ?tolerance: Float, ?min_word_length: Integer,
    #       ?feature_scaling: Symbol | String, ?tokenizer: untyped) -> void
    # rubocop:disable-next Metrics/ParameterLists
    def initialize(*categories, learning_rate: DEFAULT_LEARNING_RATE,
                   regularization: DEFAULT_REGULARIZATION,
                   max_iterations: DEFAULT_MAX_ITERATIONS,
                   tolerance: DEFAULT_TOLERANCE,
                   min_word_length: Classifier.config.min_word_length,
                   feature_scaling: DEFAULT_FEATURE_SCALING,
                   tokenizer: nil)
      super()
      @tokenizer = Tokenizer.validate!(tokenizer)
      @feature_scaling = validate_feature_scaling(feature_scaling)
      categories = categories.flatten
      @categories = categories.map { |c| c.to_s.prepare_category_name }
      @weights = @categories.to_h do |c|
        weights = {} #: Hash[Symbol, Float]
        [c, weights] #: [Symbol, Hash[Symbol, Float]]
      end
      @bias = @categories.to_h do |c|
        [c, 0.0] #: [Symbol, Float]
      end
      @vocabulary = {}
      @training_data = []
      @learning_rate = learning_rate
      @regularization = regularization
      @max_iterations = max_iterations
      @tolerance = tolerance
      @fitted = false
      @dirty = false
      @storage = nil
      @min_word_length = min_word_length
    end

    # Trains the classifier with text for a category.
    #
    #   classifier.train(spam: "Buy now!", ham: ["Hello", "Meeting tomorrow"])
    #   classifier.train(:spam, "legacy positional API")
    #
    # @rbs (?(String | Symbol)?, ?String?, **(String | Array[String])) -> void
    def train(category = nil, text = nil, **categories)
      return train_single(category, text) if category && text

      categories.each do |cat, texts|
        (texts.is_a?(Array) ? texts : [texts]).each { |t| train_single(cat, t) }
      end
    end

    # Fits the model to all accumulated training data.
    # Call this after training and before classify or probabilities; those
    # methods raise NotFittedError if the model is not already fitted.
    # weights and Marshal serialization call fit automatically when needed.
    # The fitted model is not written to storage, so #dirty? stays true
    # until #save, and #reload raises UnsavedChangesError until then.
    #
    # @rbs () -> self
    def fit
      synchronize do
        before = Trustmark.enabled? ? lr_fit_before_snapshot : nil
        if @training_data.empty?
          check_lr_fit_transition(before)
          return self
        end
        raise ArgumentError, 'At least two categories required for fitting' if @categories.size < 2

        optimize_weights
        @fitted = true
        @dirty = true
        check_lr_fit_transition(before)
      end
      self
    end

    # Returns the best matching category for the provided text.
    #
    #   classifier.classify("Buy now!") # => "Spam"
    #
    # @rbs (String) -> String
    def classify(text)
      unless Trustmark.enabled? && method(:probabilities).owner == LogisticRegression && method(:softmax).owner == LogisticRegression
        return LogisticRegression.best_label(probabilities(text))
      end

      raise NotFittedError, 'Model not fitted. Call fit() after training.' unless @fitted

      features = tokenize(text)
      synchronize do
        probs = softmax(compute_scores(features))
        categories = @categories.dup.freeze
        Contracts::Checker.new.check_logistic_probabilities(categories: categories, probabilities: probs)
        label = LogisticRegression.best_label(probs)
        Contracts::LogisticRegressionChecker.new.check_classify_result(
          { categories: categories, probabilities: probs, label: label }.freeze
        )
        label
      end
    end

    # Classifies many texts and returns the labels #classify returns, one per
    # text, in input order.
    #
    #   classifier.classify_batch(texts)                 # same as texts.map { |t| classifier.classify(t) }
    #   classifier.classify_batch(texts, parallel: true) # spreads the batch across Ractors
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
    # raises them, so an unfitted model raises NotFittedError. +workers:+
    # caps the number of Ractors; the default is the processor count, at most
    # Classifier::ParallelBatch::MAX_DEFAULT_WORKERS.
    #
    # Workers score a frozen copy of the model taken when the call starts, so
    # training during the call does not change its result. Workers never
    # build, load, or restore a model or tokenizer, and never read
    # Classifier.config. Ruby prints a one-time "Ractor is experimental"
    # warning the first time a Ractor starts in a process.
    #
    # @rbs (Array[String], ?parallel: bool, ?workers: Integer?) -> Array[String]
    def classify_batch(texts, parallel: false, workers: nil)
      ParallelBatch.classify(texts, parallel: parallel, workers: workers, scorer: LogisticRegression,
                                    tokenizer: @tokenizer, snapshot: -> { batch_snapshot }) { |text| classify(text) }
    end

    class << self
      # Raw scores (logits) of +features+ for each category. With
      # :log_normalized scaling, words the model has no weights for are
      # dropped before scaling, as they were absent from the training
      # vectors. #probabilities and the classify_batch workers both score
      # with this method.
      # @rbs (Hash[Symbol, Integer], Array[Symbol], Hash[Symbol, Hash[Symbol, Float]], Hash[Symbol, Float], Symbol)
      #   -> Hash[Symbol, Float]
      def compute_scores(features, categories, weights, bias, feature_scaling)
        scaled = features #: Hash[Symbol, Integer | Float]
        unless feature_scaling == :counts
          known = features.select { |word, _| weights.each_value.any? { |cat_weights| cat_weights.key?(word) } }
          scaled = scale_features(known, feature_scaling)
        end
        categories.to_h do |cat|
          score = bias[cat]
          scaled.each { |word, value| score += (weights[cat][word] || 0.0) * value }
          [cat, score] #: [Symbol, Float]
        end
      end

      # Turns word counts into feature values. :counts keeps raw counts
      # (2.7.2 behavior). :log_normalized takes log(1 + count) and scales the
      # document vector to length 1.
      # @rbs (Hash[Symbol, Integer], Symbol) -> Hash[Symbol, Float | Integer]
      def scale_features(features, feature_scaling)
        return features if feature_scaling == :counts

        logs = features.transform_values { |count| Math.log(1 + count) }
        norm = Math.sqrt(logs.each_value.sum { |value| value * value })
        norm.zero? ? logs : logs.transform_values { |value| value / norm }
      end

      # Applies softmax to convert scores to probabilities.
      # @rbs (Hash[Symbol, Float]) -> Hash[String, Float]
      def softmax(scores)
        max_score = scores.values.max || 0.0
        exp_scores = scores.transform_values { |s| Math.exp(s - max_score) }
        sum = exp_scores.values.sum.to_f
        exp_scores.transform_keys(&:to_s).transform_values { |e| (e / sum).to_f }
      end

      # The most probable category in +probabilities+; ties go to the first.
      # @rbs (Hash[String, Float]) -> String
      def best_label(probabilities)
        best = probabilities.max_by { |_, v| v }
        raise StandardError, 'No classifications available' unless best

        best.first
      end

      # The label for one document's term counts, scored against a snapshot
      # from #batch_snapshot. Used by classify_batch workers.
      # @rbs (Hash[Symbol, untyped], Hash[Symbol, Integer]) -> String
      def batch_label(snapshot, term_counts)
        scores = compute_scores(term_counts, snapshot[:categories], snapshot[:weights], snapshot[:bias],
                                snapshot[:feature_scaling])
        best_label(softmax(scores))
      end
    end

    # Returns probability distribution across all categories.
    # Probabilities are well-calibrated (unlike Naive Bayes).
    # Raises NotFittedError if model has not been fitted.
    #
    #   classifier.probabilities("Buy now!")
    #   # => {"Spam" => 0.92, "Ham" => 0.08}
    #
    # @rbs (String) -> Hash[String, Float]
    def probabilities(text)
      raise NotFittedError, 'Model not fitted. Call fit() after training.' unless @fitted

      features = tokenize(text)
      synchronize do
        probs = softmax(compute_scores(features))
        if Trustmark.enabled? && method(:softmax).owner == LogisticRegression
          Contracts::Checker.new.check_logistic_probabilities(categories: @categories, probabilities: probs)
        end
        probs
      end
    end

    # Returns log-odds scores for each category (before softmax).
    # Raises NotFittedError if model has not been fitted.
    #
    # @rbs (String) -> Hash[String, Float]
    def classifications(text)
      raise NotFittedError, 'Model not fitted. Call fit() after training.' unless @fitted

      features = tokenize(text)
      synchronize do
        logits = compute_scores(features).transform_keys(&:to_s)
        if Trustmark.enabled? && method(:compute_scores).owner == LogisticRegression
          Contracts::Checker.new.check_logistic_logits(categories: @categories, logits: logits)
        end
        logits
      end
    end

    # Returns feature weights for a category, sorted by importance.
    # Positive weights indicate the feature supports the category.
    #
    #   classifier.weights(:spam)
    #   # => {:free => 2.3, :buy => 1.8, :money => 1.5, ...}
    #
    # @rbs (String | Symbol, ?limit: Integer?) -> Hash[Symbol, Float]
    def weights(category, limit: nil)
      fit unless @fitted

      cat = category.to_s.prepare_category_name
      raise StandardError, "No such category: #{cat}" unless @weights.key?(cat)

      sorted = @weights[cat].sort_by { |_, v| -v.abs }
      sorted = sorted.first(limit) if limit
      sorted.to_h
    end

    # Returns the list of categories.
    #
    # @rbs () -> Array[String]
    def categories
      synchronize { @categories.map(&:to_s) }
    end

    # Adds a new category to the classifier.
    # Allows dynamic category creation for CLI and incremental training.
    #
    # @rbs (String | Symbol) -> void
    def add_category(category)
      cat = category.to_s.prepare_category_name
      synchronize do
        before = Trustmark.enabled? ? lr_add_category_before_snapshot(cat) : nil
        unless @categories.include?(cat)
          @categories << cat
          @weights[cat] = {}
          @bias[cat] = 0.0
          @fitted = false
          @dirty = true
        end
        check_lr_add_category_transition(before, cat) if before
      end
    end

    # Returns true if the model has been fitted.
    #
    # @rbs () -> bool
    def fitted?
      @fitted
    end

    # Returns true if there are unsaved changes.
    #
    # @rbs () -> bool
    def dirty?
      @dirty || saving?
    end

    # Provides training methods for the categories.
    #   classifier.train_spam "Buy now!"
    def method_missing(name, *args)
      category_match = name.to_s.match(/train_(\w+)/)
      return super unless category_match

      category = category_match[1].to_s.prepare_category_name
      raise StandardError, "No such category: #{category}" unless @categories.include?(category)

      args.each { |text| train(category, text) }
    end

    # @rbs (Symbol, ?bool) -> bool
    def respond_to_missing?(name, include_private = false)
      !!(name.to_s =~ /train_(\w+)/) || super
    end

    # Returns a hash representation of the classifier state.
    # Does NOT auto-fit; saves current state including unfitted models.
    #
    # @rbs (?untyped) -> Hash[Symbol, untyped]
    def as_json(_options = nil)
      synchronize { as_json_unlocked }
    end

    # The hash #as_json returns, built without taking the lock.
    # @rbs () -> Hash[Symbol, untyped]
    def as_json_unlocked
      {
        version: 1,
        type: 'logistic_regression',
        categories: @categories.map(&:to_s),
        weights: @weights.transform_keys(&:to_s).transform_values { |v| v.transform_keys(&:to_s) },
        bias: @bias.transform_keys(&:to_s),
        vocabulary: @vocabulary.keys.map(&:to_s),
        training_data: @training_data.map { |d| { category: d[:category].to_s, features: d[:features].transform_keys(&:to_s) } },
        learning_rate: @learning_rate,
        regularization: @regularization,
        max_iterations: @max_iterations,
        tolerance: @tolerance,
        fitted: @fitted,
        min_word_length: @min_word_length,
        feature_scaling: @feature_scaling.to_s
      }.tap { |data| data[:tokenizer] = Tokenizer.dump(@tokenizer) if @tokenizer }
    end
    private :as_json_unlocked

    # Serializes the classifier state to a JSON string.
    #
    # @rbs (?untyped) -> String
    def to_json(_options = nil)
      JSON.generate(as_json)
    end

    # Loads a classifier from a JSON string or Hash.
    #
    # @rbs (String | Hash[String, untyped]) -> LogisticRegression
    def self.from_json(json)
      data = json.is_a?(String) ? JSON.parse(json) : json
      raise ArgumentError, "Invalid classifier type: #{data['type']}" unless data['type'] == 'logistic_regression'

      categories = data['categories'].map(&:to_sym)
      instance = allocate
      instance.send(:mu_initialize)
      instance.storage = nil
      instance.send(:restore_state, data, categories)
      instance
    end

    # Saves the classifier to the configured storage.
    #
    # @rbs () -> void
    def save
      raise ArgumentError, 'No storage configured' unless storage

      write_snapshot { |json| storage.write(json) }
    end

    # Saves the classifier state to a file.
    #
    # @rbs (String) -> Integer
    def save_to_file(path)
      write_snapshot { |json| File.write(path, json) }
    end

    # Loads a classifier from the configured storage.
    #
    # @rbs (storage: Storage::Base) -> LogisticRegression
    def self.load(storage:)
      data = storage.read
      raise StorageError, 'No saved state found' unless data

      instance = from_json(data)
      instance.storage = storage
      instance
    end

    # Loads a classifier from a file.
    #
    # @rbs (String) -> LogisticRegression
    def self.load_from_file(path)
      from_json(File.read(path))
    end

    # Reloads the classifier from storage, raising if there are unsaved changes.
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

    # Custom marshal serialization to exclude mutex state.
    #
    # @rbs () -> Array[untyped]
    def marshal_dump
      fit unless @fitted
      data = [@categories, @weights, @bias, @vocabulary, @learning_rate, @regularization,
              @max_iterations, @tolerance, @fitted, @min_word_length, @feature_scaling]
      data << @tokenizer if @tokenizer
      data
    end

    # Custom marshal deserialization to recreate mutex.
    #
    # @rbs (Array[untyped]) -> void
    def marshal_load(data)
      mu_initialize
      @categories, @weights, @bias, @vocabulary, @learning_rate, @regularization,
        @max_iterations, @tolerance, @fitted, @min_word_length, feature_scaling = data
      # Models dumped by 2.7.2 have no scaling entry and were trained on raw counts.
      @feature_scaling = validate_feature_scaling(feature_scaling || :counts)
      @tokenizer = data[11]
      @training_data = []
      @dirty = false
      @storage = nil
    end

    # Loads a classifier from a checkpoint.
    #
    # @rbs (storage: Storage::Base, checkpoint_id: String) -> LogisticRegression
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

    # Trains the classifier from an IO stream.
    # Each line in the stream is treated as a separate document.
    # Note: The model is NOT automatically fitted after streaming.
    # Call #fit to train the model after adding all data.
    #
    # @example Train from a file
    #   classifier.train_from_stream(:spam, File.open('spam_corpus.txt'))
    #   classifier.fit  # Required to train the model
    #
    # @example With progress tracking
    #   classifier.train_from_stream(:spam, io, batch_size: 500) do |progress|
    #     puts "#{progress.completed} documents processed"
    #   end
    #   classifier.fit
    #
    # @rbs (?(String | Symbol | nil), ?IO?, ?batch_size: Integer, **IO) { (Streaming::Progress) -> void } -> void
    def train_from_stream(category = nil, io = nil, batch_size: Streaming::DEFAULT_BATCH_SIZE, **categories, &)
      raise ArgumentError, 'Provide either (category, io) or keyword category: io pairs' if category.nil? && io.nil? && categories.empty?
      raise ArgumentError, 'Provide both category and io, or use keyword arguments' if [category, io].one?(&:nil?)

      pairs = category && io ? { category => io } : categories
      pairs.each do |cat, stream|
        stream_train_category(cat, stream, batch_size:, &)
      end
    end

    # Trains the classifier with an array of documents in batches.
    # Note: The model is NOT automatically fitted after batch training.
    # Call #fit to train the model after adding all data.
    #
    # @example Positional style
    #   classifier.train_batch(:spam, documents, batch_size: 100)
    #   classifier.fit
    #
    # @example Keyword style
    #   classifier.train_batch(spam: documents, ham: other_docs)
    #   classifier.fit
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

    private

    # Trains from an IO stream with a single category.
    # @rbs (String | Symbol, IO, batch_size: Integer) { (Streaming::Progress) -> void } -> void
    def stream_train_category(category, io, batch_size:)
      category = category.to_s.prepare_category_name
      raise ArgumentError, "No such category: #{category}" unless @categories.include?(category)
      raise ArgumentError, 'Stream must respond to #each_line' unless io.respond_to?(:each_line)

      reader = Streaming::LineReader.new(io, batch_size: batch_size)
      total = reader.estimate_line_count
      progress = Streaming::Progress.new(total: total)

      reader.each_batch do |batch|
        synchronize do
          train_batch_unlocked(category, batch)
        end
        progress.completed += batch.size
        progress.current_batch += 1
        yield progress if block_given?
      end
    end

    # Trains a batch of documents for a single category.
    # @rbs (String | Symbol, Array[String], ?batch_size: Integer) { (Streaming::Progress) -> void } -> void
    def train_batch_for_category(category, documents, batch_size: Streaming::DEFAULT_BATCH_SIZE)
      category = category.to_s.prepare_category_name
      raise StandardError, "No such category: #{category}" unless @categories.include?(category)

      progress = Streaming::Progress.new(total: documents.size)

      documents.each_slice(batch_size) do |batch|
        synchronize do
          train_batch_unlocked(category, batch)
        end
        progress.completed += batch.size
        progress.current_batch += 1
        yield progress if block_given?
      end
    end

    # Core training logic for a single category and text.
    # @rbs (String | Symbol, String) -> void
    def train_single(category, text)
      category = category.to_s.prepare_category_name
      raise StandardError, "No such category: #{category}" unless @categories.include?(category)

      features = tokenize(text)
      synchronize do
        before = Trustmark.enabled? ? lr_train_before_snapshot(1, features.keys) : nil
        features.each_key { |word| @vocabulary[word] = true }
        @training_data << { category: category, features: features }
        @fitted = false
        @dirty = true
        check_lr_train_transition(before) if before
      end
    end

    # @rbs (Symbol, Array[String]) -> void
    def train_batch_unlocked(category, batch)
      added_words = nil #: Array[Symbol]?
      before = nil #: Hash[Symbol, untyped]?
      if Trustmark.enabled?
        added_words = [] #: Array[Symbol]
        before = lr_train_before_snapshot(batch.size, added_words)
      end
      batch.each do |text|
        features = tokenize(text)
        features.each_key do |word|
          @vocabulary[word] = true
          added_words << word if added_words
        end
        @training_data << { category: category, features: features }
      end
      @fitted = false
      @dirty = true
      check_lr_train_transition(before.merge(added_words: added_words.uniq.freeze).freeze) if before && added_words
    end

    # @rbs (Integer, Array[Symbol]) -> Hash[Symbol, untyped]
    def lr_train_before_snapshot(added_docs, added_words)
      {
        categories: @categories.dup.freeze,
        training_data_size: @training_data.size,
        added_docs: added_docs,
        added_words: added_words.dup.freeze
      }.freeze
    end

    # @rbs (Hash[Symbol, untyped]) -> void
    def check_lr_train_transition(before)
      after = {
        categories: @categories.dup.freeze,
        training_data_size: @training_data.size,
        vocabulary_keys: @vocabulary.keys.freeze,
        fitted: @fitted,
        dirty: @dirty
      }.freeze
      Contracts::LogisticRegressionChecker.new.check_train_transition(before, after)
      nil
    end

    # @rbs (Symbol) -> Hash[Symbol, untyped]
    def lr_add_category_before_snapshot(cat)
      {
        category: cat,
        existed: @categories.include?(cat),
        categories: @categories.dup.freeze,
        fitted: @fitted,
        dirty: @dirty
      }.freeze
    end

    # @rbs (Hash[Symbol, untyped], Symbol) -> void
    def check_lr_add_category_transition(before, cat)
      after = {
        categories: @categories.dup.freeze,
        new_weights: @weights[cat],
        new_bias: @bias[cat],
        fitted: @fitted,
        dirty: @dirty
      }.freeze
      Contracts::LogisticRegressionChecker.new.check_add_category_transition(before, after)
      nil
    end

    # @rbs () -> Hash[Symbol, untyped]
    def lr_fit_before_snapshot
      {
        training_data_size: @training_data.size,
        fitted: @fitted,
        dirty: @dirty
      }.freeze
    end

    # @rbs (Hash[Symbol, untyped]?) -> void
    def check_lr_fit_transition(before)
      return unless before

      after = {
        categories: @categories.dup.freeze,
        weights: @weights,
        bias: @bias,
        vocabulary_keys: @vocabulary.keys.freeze,
        training_data_size: @training_data.size,
        fitted: @fitted,
        dirty: @dirty
      }.freeze
      Contracts::LogisticRegressionChecker.new.check_fit_transition(before, after)
      nil
    end

    # Optimizes weights with per-sample SGD and L2 regularization.
    # Training continues from the current weights and bias. With the native
    # extension each epoch runs in C; both backends do the same arithmetic.
    # @rbs () -> void
    def optimize_weights
      return if @training_data.empty?

      initialize_weights
      problem = build_training_problem
      trainer = native_trainer?(problem) ? NativeTrainer.new(problem) : RubyTrainer.new(problem)
      prev_loss = Float::INFINITY

      @max_iterations.times do
        total_loss = trainer.epoch((0...problem.samples).to_a.shuffle, @learning_rate, @regularization)
        break if (prev_loss - total_loss).abs < @tolerance

        prev_loss = total_loss
      end

      store_trained_weights(problem.index, trainer.weights, trainer.bias)
      @training_data = []
    end

    # @rbs () -> void
    def initialize_weights
      @vocabulary.each_key do |word|
        @categories.each { |cat| @weights[cat][word] ||= 0.0 }
      end
    end

    # Copies the model and training data into arrays: one dense weight row
    # per category, and every sample's word columns and feature values
    # packed end to end.
    # @rbs () -> TrainingProblem
    def build_training_problem
      index = {} #: Hash[Symbol, Integer]
      @categories.each { |cat| @weights[cat].each_key { |word| index[word] ||= index.size } }
      problem = TrainingProblem.new(index, dense_weights(index), @categories.map { |cat| @bias[cat] })
      @training_data.each do |sample|
        label = @categories.index(sample[:category]) or
          raise ArgumentError, "Training data has unknown category: #{sample[:category]}"
        problem.add_sample(scale_features(sample[:features]), label)
      end
      problem
    end

    # @rbs (Hash[Symbol, Integer]) -> Array[Array[Float]]
    def dense_weights(index)
      @categories.map do |cat|
        row = Array.new(index.size, 0.0)
        @weights[cat].each { |word, value| row[index.fetch(word)] = value }
        row
      end
    end

    # @rbs (Hash[Symbol, Integer], Array[Array[Float]], Array[Float]) -> void
    def store_trained_weights(index, weights, bias)
      @categories.each_with_index do |cat, c|
        row = weights[c]
        cat_weights = @weights[cat]
        cat_weights.each_key { |word| cat_weights[word] = row[index.fetch(word)] }
        @bias[cat] = bias[c]
      end
    end

    # @rbs (TrainingProblem) -> bool
    def native_trainer?(problem)
      Classifier::LSI.native_available? && !problem.index.empty?
    end

    # Turns word counts into the values the model is trained and scored on.
    # @rbs (Hash[Symbol, Integer]) -> Hash[Symbol, Float | Integer]
    def scale_features(features)
      LogisticRegression.scale_features(features, @feature_scaling)
    end

    # Computes raw scores (logits) for each category.
    # @rbs (Hash[Symbol, Integer]) -> Hash[Symbol, Float]
    def compute_scores(features)
      LogisticRegression.compute_scores(features, @categories, @weights, @bias, @feature_scaling)
    end

    # The methods #classify calls. A subclass that overrides any of them runs
    # classify_batch serially, since workers score with LogisticRegression's own.
    SCORING_METHODS = %i[classify probabilities tokenize compute_scores scale_features softmax].freeze
    private_constant :SCORING_METHODS

    # A copy of the state #probabilities reads, for classify_batch workers,
    # or nil when the batch must run serially: the model is not fitted (so
    # the serial path raises NotFittedError before any Ractor starts), or a
    # subclass changes how texts are tokenized or scored.
    # @rbs () -> Hash[Symbol, untyped]?
    def batch_snapshot
      return nil unless @fitted
      return nil unless SCORING_METHODS.all? { |name| method(name).owner == LogisticRegression }

      synchronize do
        {
          categories: @categories.dup,
          weights: @weights.transform_values(&:dup),
          bias: @bias.dup,
          feature_scaling: @feature_scaling,
          min_word_length: @min_word_length
        }
      end
    end

    # @rbs (untyped) -> Symbol
    def validate_feature_scaling(scaling)
      symbol = scaling.to_s.to_sym
      return symbol if FEATURE_SCALINGS.include?(symbol)

      raise ArgumentError, "Unknown feature_scaling: #{scaling.inspect} (expected one of #{FEATURE_SCALINGS.join(', ')})"
    end

    # Applies softmax to convert scores to probabilities.
    # @rbs (Hash[Symbol, Float]) -> Hash[String, Float]
    def softmax(scores)
      LogisticRegression.softmax(scores)
    end

    # Restores classifier state from JSON string.
    # @rbs (String, ?reject_dirty: bool) -> void
    def restore_from_json(json, reject_dirty: false)
      data = JSON.parse(json)
      categories = data['categories'].map(&:to_sym)
      tokenizer = Tokenizer.load(data['tokenizer'])
      synchronize do
        raise UnsavedChangesError, 'Unsaved changes would be lost. Call save first or use reload!' if reject_dirty && dirty?

        restore_state(data, categories, tokenizer: tokenizer)
      end
    end

    # Term counts of +text+: String#word_hash, or the custom tokenizer's terms.
    # @rbs (String) -> Hash[Symbol, Integer]
    def tokenize(text)
      @tokenizer ? Tokenizer.term_counts(@tokenizer, text) : text.word_hash(@min_word_length)
    end

    # Restores classifier state from parsed JSON data.
    # @rbs (Hash[String, untyped], Array[Symbol], ?tokenizer: untyped) -> void
    def restore_state(data, categories, tokenizer: :load)
      @tokenizer = tokenizer == :load ? Tokenizer.load(data['tokenizer']) : tokenizer # first, so a bad tokenizer changes nothing
      @categories = categories
      restore_weights_and_bias(data)
      restore_hyperparameters(data)
      @fitted = data.fetch('fitted', true)
      @dirty = false
      @min_word_length = data['min_word_length'] || Classifier.config.min_word_length
      # Models saved by 2.7.2 have no feature_scaling and were trained on raw counts.
      @feature_scaling = validate_feature_scaling(data.fetch('feature_scaling', 'counts'))
    end

    def restore_weights_and_bias(data)
      @weights = {}
      @bias = {}
      data['weights'].each { |cat, words| @weights[cat.to_sym] = words.transform_keys(&:to_sym).transform_values(&:to_f) }
      data['bias'].each { |cat, value| @bias[cat.to_sym] = value.to_f }
      @vocabulary = data['vocabulary'].to_h { |v| [v.to_sym, true] }
      @training_data = (data['training_data'] || []).map do |d|
        { category: d['category'].to_sym, features: d['features'].transform_keys(&:to_sym).transform_values(&:to_i) }
      end
    end

    def restore_hyperparameters(data)
      @learning_rate = data['learning_rate']
      @regularization = data['regularization']
      @max_iterations = data['max_iterations']
      @tolerance = data['tolerance']
    end
  end
end
