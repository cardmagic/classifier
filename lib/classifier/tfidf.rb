# rbs_inline: enabled

# Author::    Lucas Carlson  (mailto:lucas@rufy.com)
# Copyright:: Copyright (c) 2024 Lucas Carlson
# License::   LGPL

require 'json'
require 'mutex_m'
require_relative 'tfidf/term_math'

module Classifier
  # TF-IDF vectorizer: transforms text to weighted feature vectors.
  # Downweights common words, upweights discriminative terms.
  #
  # Example:
  #   tfidf = Classifier::TFIDF.new
  #   tfidf.fit(["Dogs are great pets", "Cats are independent"])
  #   tfidf.transform("Dogs are loyal")  # => {:dog=>0.7071..., :loyal=>0.7071...}
  #
  class TFIDF # rubocop:disable Metrics/ClassLength
    include TermMath
    include Mutex_m
    include LockedSave
    include Streaming

    # @rbs @min_df: Integer | Float
    # @rbs @max_df: Integer | Float
    # @rbs @ngram_range: Array[Integer]
    # @rbs @sublinear_tf: bool
    # @rbs @vocabulary: Hash[Symbol, Integer]
    # @rbs @idf: Hash[Symbol, Float]
    # @rbs @num_documents: Integer
    # @rbs @fitted: bool
    # @rbs @dirty: bool
    # @rbs @storage: Storage::Base?
    # @rbs @min_word_length: Integer
    # @rbs @tokenizer: untyped
    # @rbs @_mutex: Thread::Mutex?
    # @rbs @fits_in_flight: Integer?
    # @rbs @reload_generation: Integer?

    attr_reader :vocabulary, :idf, :num_documents, :min_df, :max_df

    # The custom tokenizer, or nil for the built-in String#clean_word_hash pipeline.
    attr_reader :tokenizer #: untyped
    attr_accessor :storage

    # Creates a new TF-IDF vectorizer.
    # - min_df/max_df: filter terms by document frequency (Integer for count, Float for proportion)
    # - ngram_range: [1,1] for unigrams, [1,2] for unigrams+bigrams
    # - sublinear_tf: use 1 + log(tf) instead of raw term frequency
    # - min_word_length: minimum word length filter in tokenization
    #
    # - tokenizer: an object that responds to tokenize(text). It replaces the
    #   built-in pipeline (min_word_length is then ignored) and cannot be
    #   combined with an ngram_range other than [1, 1]; use
    #   Classifier::Tokenizer::NGram for n-grams instead.
    #
    # @rbs (?min_df: Integer | Float, ?max_df: Integer | Float,
    #       ?ngram_range: Array[Integer], ?sublinear_tf: bool, ?min_word_length: Integer,
    #       ?tokenizer: untyped) -> void
    def initialize(min_df: 1, max_df: 1.0, ngram_range: [1, 1], sublinear_tf: false, # rubocop:disable Metrics/ParameterLists
                   min_word_length: Classifier.config.min_word_length, tokenizer: nil)
      super()
      validate_df!(min_df, 'min_df')
      validate_df!(max_df, 'max_df')
      validate_ngram_range!(ngram_range)
      @tokenizer = Tokenizer.validate!(tokenizer)
      if @tokenizer && ngram_range != [1, 1]
        raise ArgumentError, 'tokenizer: cannot be combined with ngram_range; use Classifier::Tokenizer::NGram instead'
      end

      @min_df = min_df
      @max_df = max_df
      @ngram_range = ngram_range
      @sublinear_tf = sublinear_tf
      @vocabulary = {}
      @idf = {}
      @num_documents = 0
      @fitted = false
      @dirty = false
      @storage = nil
      @min_word_length = min_word_length
    end

    # Learns vocabulary and IDF weights from the corpus.
    # @rbs (Array[String]) -> self
    def fit(documents)
      raise ArgumentError, 'documents must be an array' unless documents.is_a?(Array)
      raise ArgumentError, 'documents cannot be empty' if documents.empty?

      track_fit { fit_until_consistent(documents) }
      self
    end

    # Transforms a document into a normalized TF-IDF vector.
    # @rbs (String) -> Hash[Symbol, Float]
    def transform(document)
      fitted, vocabulary, idf, sublinear_tf, tokenizer, ngram_range, min_word_length = synchronize do
        [@fitted, @vocabulary, @idf, @sublinear_tf, @tokenizer, @ngram_range.dup, @min_word_length]
      end
      raise NotFittedError, 'TFIDF has not been fitted. Call fit first.' unless fitted

      terms = extract_terms(document, tokenizer: tokenizer, ngram_range: ngram_range, min_word_length: min_word_length)
      result = {} #: Hash[Symbol, Float]

      terms.each do |term, tf|
        next unless vocabulary.key?(term)

        tf_value = sublinear_tf && tf.positive? ? 1 + Math.log(tf) : tf.to_f
        result[term] = (tf_value * idf[term]).to_f
      end

      normalized = normalize_vector(result)
      check_tfidf_transform(normalized, vocabulary) if Trustmark.enabled?
      normalized
    end

    # Fits and transforms in one step.
    # @rbs (Array[String]) -> Array[Hash[Symbol, Float]]
    def fit_transform(documents)
      fit(documents)
      documents.map { |doc| transform(doc) }
    end

    # Returns vocabulary terms in index order.
    # @rbs () -> Array[Symbol]
    def feature_names
      @vocabulary.keys.sort_by { |term| @vocabulary[term] }
    end

    # @rbs () -> bool
    def fitted?
      @fitted
    end

    # Returns true if there are unsaved changes.
    # @rbs () -> bool
    def dirty?
      @dirty || saving? || @fits_in_flight.to_i.positive?
    end

    # Saves the vectorizer to the configured storage.
    # @rbs () -> void
    def save
      raise ArgumentError, 'No storage configured' unless storage

      write_snapshot { |json| storage.write(json) }
    end

    # Saves the vectorizer state to a file.
    # @rbs (String) -> Integer
    def save_to_file(path)
      write_snapshot { |json| File.write(path, json) }
    end

    # Loads a vectorizer from the configured storage.
    # @rbs (storage: Storage::Base) -> TFIDF
    def self.load(storage:)
      data = storage.read
      raise StorageError, 'No saved state found' unless data

      instance = from_json(data)
      instance.storage = storage
      instance
    end

    # Loads a vectorizer from a file.
    # @rbs (String) -> TFIDF
    def self.load_from_file(path)
      from_json(File.read(path))
    end

    # Reloads the vectorizer from storage, raising if there are unsaved changes.
    # @rbs () -> self
    def reload
      raise ArgumentError, 'No storage configured' unless storage
      raise UnsavedChangesError, 'Unsaved changes would be lost. Call save first or use reload!' if dirty?

      data = storage.read
      raise StorageError, 'No saved state found' unless data

      restore_from_json(data, reject_dirty: true)
      self
    end

    # Force reloads the vectorizer from storage, discarding any unsaved changes.
    # @rbs () -> self
    def reload!
      raise ArgumentError, 'No storage configured' unless storage

      data = storage.read
      raise StorageError, 'No saved state found' unless data

      restore_from_json(data)
      self
    end

    # Drops the locks, so Ractor.make_shareable accepts a fitted vectorizer. A
    # frozen vectorizer cannot change, so reads need no lock, and a fit that is
    # in progress cannot store its result.
    # @rbs () -> self
    def freeze
      synchronize do
        next self if frozen?

        @fits_in_flight = 0
        @save_lock = nil
        @_mutex = nil
        super()
      end
    end

    # @rbs [T] () { () -> T } -> T
    def synchronize(&)
      mutex = @_mutex
      return yield unless mutex

      mutex.synchronize(&)
    end

    # @rbs (?untyped) -> Hash[Symbol, untyped]
    def as_json(_options = nil)
      synchronize { as_json_unlocked }
    end

    # @rbs (?untyped) -> String
    def to_json(_options = nil)
      JSON.generate(as_json)
    end

    # Loads a vectorizer from JSON.
    # @rbs (String | Hash[String, untyped]) -> TFIDF
    def self.from_json(json)
      data = json.is_a?(String) ? JSON.parse(json) : json
      raise ArgumentError, "Invalid vectorizer type: #{data['type']}" unless data['type'] == 'tfidf'

      instance = new(
        min_df: data['min_df'],
        max_df: data['max_df'],
        ngram_range: data['ngram_range'],
        sublinear_tf: data['sublinear_tf'],
        min_word_length: data['min_word_length'] || Classifier.config.min_word_length,
        tokenizer: Tokenizer.load(data['tokenizer'])
      )

      instance.instance_variable_set(:@vocabulary, symbolize_keys(data['vocabulary']))
      instance.instance_variable_set(:@idf, symbolize_keys(data['idf']))
      instance.instance_variable_set(:@num_documents, data['num_documents'])
      instance.instance_variable_set(:@fitted, data['fitted'])
      instance.instance_variable_set(:@dirty, false)
      instance.instance_variable_set(:@storage, nil)

      instance
    end

    # @rbs () -> Array[untyped]
    def marshal_dump
      data = [@min_df, @max_df, @ngram_range, @sublinear_tf, @vocabulary, @idf, @num_documents, @fitted,
              @min_word_length]
      data << @tokenizer if @tokenizer
      data
    end

    # @rbs (Array[untyped]) -> void
    def marshal_load(data)
      mu_initialize
      @min_df, @max_df, @ngram_range, @sublinear_tf, @vocabulary, @idf, @num_documents, @fitted,
        @min_word_length = data
      @min_word_length ||= Classifier.config.min_word_length
      @tokenizer = data[9]
      @dirty = false
      @storage = nil
    end

    # Loads a vectorizer from a checkpoint.
    #
    # @rbs (storage: Storage::Base, checkpoint_id: String) -> TFIDF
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

    # Fits the vectorizer from an IO stream.
    # Collects all documents from the stream, then fits the model.
    # Note: All documents must be collected in memory for IDF calculation.
    #
    # @example Fit from a file
    #   tfidf.fit_from_stream(File.open('corpus.txt'))
    #
    # @example With progress tracking
    #   tfidf.fit_from_stream(io, batch_size: 500) do |progress|
    #     puts "#{progress.completed} documents loaded"
    #   end
    #
    # @rbs (IO | Classifier::Streaming::MultiIO, ?batch_size: Integer) -> self
    # @rbs (IO | Classifier::Streaming::MultiIO, ?batch_size: Integer) { (Streaming::Progress) -> void } -> self
    def fit_from_stream(io, batch_size: Streaming::DEFAULT_BATCH_SIZE)
      reader = Streaming::LineReader.new(io, batch_size: batch_size)
      total = reader.estimate_line_count
      progress = Streaming::Progress.new(total: total)

      documents = [] #: Array[String]

      reader.each_batch do |batch|
        documents.concat(batch)
        progress.completed += batch.size
        progress.current_batch += 1
        yield progress if block_given?
      end

      fit(documents) unless documents.empty?
      self
    end

    # TFIDF doesn't support train_from_stream (use fit_from_stream instead).
    # This method raises NotImplementedError with guidance.
    #
    # @rbs (*untyped, **untyped) -> void
    def train_from_stream(*) # steep:ignore
      raise NotImplementedError, 'TFIDF uses fit_from_stream instead of train_from_stream'
    end

    # TFIDF doesn't support train_batch (use fit instead).
    # This method raises NotImplementedError with guidance.
    #
    # @rbs (*untyped, **untyped) -> void
    def train_batch(*) # steep:ignore
      raise NotImplementedError, 'TFIDF uses fit instead of train_batch'
    end

    private

    # Builds the state hash without taking the lock. #as_json synchronizes
    # before calling it; LockedSave#write_snapshot calls it while it already
    # holds the lock.
    # @rbs () -> untyped
    def as_json_unlocked
      data = {
        version: 1,
        type: 'tfidf',
        min_df: @min_df,
        max_df: @max_df,
        ngram_range: @ngram_range,
        sublinear_tf: @sublinear_tf,
        vocabulary: @vocabulary,
        idf: @idf,
        num_documents: @num_documents,
        fitted: @fitted,
        min_word_length: @min_word_length
      } #: Hash[Symbol, untyped]
      data[:tokenizer] = Tokenizer.dump(@tokenizer) if @tokenizer
      data
    end

    # Restores vectorizer state from JSON string.
    # @rbs (String, ?reject_dirty: bool) -> void
    def restore_from_json(json, reject_dirty: false)
      data = JSON.parse(json)
      tokenizer = Tokenizer.load(data['tokenizer'])

      synchronize do
        raise UnsavedChangesError, 'Unsaved changes would be lost. Call save first or use reload!' if reject_dirty && dirty?

        @tokenizer = tokenizer
        @min_df = data['min_df']
        @max_df = data['max_df']
        @ngram_range = data['ngram_range']
        @sublinear_tf = data['sublinear_tf']
        @min_word_length = data['min_word_length'] || Classifier.config.min_word_length
        @vocabulary = self.class.send(:symbolize_keys, data['vocabulary'])
        @idf = self.class.send(:symbolize_keys, data['idf'])
        @num_documents = data['num_documents']
        @fitted = data['fitted']
        @reload_generation = @reload_generation.to_i + 1
        @dirty = false
      end
    end

    # Counts a fit as in progress while the block runs, so #dirty? is true and
    # #reload refuses.
    # @rbs () { () -> void } -> void
    def track_fit
      counted = false
      begin
        synchronize do
          @fits_in_flight = @fits_in_flight.to_i + 1
          counted = true
        end
        yield
      ensure
        synchronize { @fits_in_flight = @fits_in_flight.to_i - 1 unless frozen? } if counted
      end
    end

    # @rbs (Array[String]) -> void
    def fit_until_consistent(documents)
      num_documents = documents.size
      loop do
        config = synchronize { fit_config_snapshot(num_documents) }
        document_frequencies = count_document_frequencies(
          documents,
          tokenizer: config[:tokenizer],
          ngram_range: config[:ngram_range],
          min_word_length: config[:min_word_length]
        )
        vocabulary, idf = build_vocabulary_and_idf(document_frequencies, num_documents, config[:min_bound], config[:max_bound])
        committed = synchronize do
          commit_fit_unlocked?(config, num_documents, vocabulary, idf, document_frequencies)
        end
        break if committed
      end
    end

    # @rbs (Integer) -> Hash[Symbol, untyped]
    def fit_config_snapshot(num_documents)
      min_bound, max_bound = df_bounds(num_documents)
      {
        generation: @reload_generation.to_i,
        min_bound: min_bound,
        max_bound: max_bound,
        tokenizer: @tokenizer,
        ngram_range: @ngram_range.dup,
        min_word_length: @min_word_length
      }
    end

    # @rbs (Hash[Symbol, untyped], Integer, Hash[Symbol, Integer], Hash[Symbol, Float], Hash[Symbol, Integer]) -> bool
    def commit_fit_unlocked?(config, num_documents, vocabulary, idf, document_frequencies)
      return false unless @reload_generation.to_i == config[:generation]

      @num_documents = num_documents
      @vocabulary = vocabulary
      @idf = idf
      @fitted = true
      @dirty = true
      check_tfidf_fit(num_documents, document_frequencies, config[:min_bound], config[:max_bound]) if Trustmark.enabled?
      true
    end

    # @rbs (untyped, ?freeze: bool?) -> void
    def initialize_clone(other, freeze: nil)
      super
      return unless freeze || (freeze.nil? && other.frozen?)

      @_mutex = nil
    end

    # @rbs (untyped) -> void
    def initialize_copy(_other)
      super
      mu_initialize
      @fits_in_flight = 0
      @save_lock = nil
    end

    # @rbs (String, ?tokenizer: untyped, ?ngram_range: Array[Integer], ?min_word_length: Integer) -> Hash[Symbol, Integer]
    def extract_terms(document, tokenizer: @tokenizer, ngram_range: @ngram_range, min_word_length: @min_word_length)
      return Tokenizer.term_counts(tokenizer, document) if tokenizer

      result = Hash.new(0)

      if ngram_range[0] <= 1
        word_hash = document.clean_word_hash(min_word_length)
        word_hash.each { |term, count| result[term] += count }
      end

      return result if ngram_range[1] <= 1

      tokens = tokenize_for_ngrams(document, min_word_length: min_word_length)
      (2..ngram_range[1]).each do |n|
        next if n < ngram_range[0]

        generate_ngrams(tokens, n).each { |ngram| result[ngram] += 1 }
      end

      result
    end

    # @rbs (String, ?min_word_length: Integer) -> Array[String]
    def tokenize_for_ngrams(document, min_word_length: @min_word_length)
      document
        .gsub(/[^\w\s]/, '')
        .split
        .map(&:downcase)
        .reject { |w| w.length < min_word_length || String::CORPUS_SKIP_WORDS.include?(w) }
        .map(&:stem)
    end

    # @rbs (Array[String], Integer) -> Array[Symbol]
    def generate_ngrams(tokens, n) # rubocop:disable Naming/MethodParameterName
      count = ngram_window_count(tokens.size, n)
      return [] if count.zero?

      Array.new(count) { |index| (tokens[index, n] || []).join('_').intern }
    end

    # @rbs (Integer) -> [Integer, Integer]
    def df_bounds(num_docs)
      [
        @min_df.is_a?(Float) ? (@min_df * num_docs).ceil : @min_df,
        @max_df.is_a?(Float) ? (@max_df * num_docs).floor : @max_df
      ]
    end

    # @rbs (Integer, Integer) -> bool
    def within_df_bounds?(doc_freq, num_docs)
      min_bound, max_bound = df_bounds(num_docs)
      doc_freq.between?(min_bound, max_bound)
    end

    # @rbs (Hash[Symbol, Float]) -> Hash[Symbol, Float]
    def normalize_vector(vector)
      return vector if vector.empty?

      magnitude = Math.sqrt(vector.values.sum { |v| v * v })
      return vector if magnitude.zero?

      vector.transform_values { |v| v / magnitude }
    end

    # @rbs (Array[String], ?tokenizer: untyped, ?ngram_range: Array[Integer], ?min_word_length: Integer) -> Hash[Symbol, Integer]
    def count_document_frequencies(documents, tokenizer: @tokenizer, ngram_range: @ngram_range, min_word_length: @min_word_length)
      document_frequencies = Hash.new(0) #: Hash[Symbol, Integer]
      documents.each do |doc|
        extract_terms(doc, tokenizer: tokenizer, ngram_range: ngram_range, min_word_length: min_word_length).each_key do |term|
          document_frequencies[term] += 1
        end
      end
      document_frequencies
    end

    # @rbs (Hash[Symbol, Integer], Integer, Integer, Integer) -> [Hash[Symbol, Integer], Hash[Symbol, Float]]
    def build_vocabulary_and_idf(document_frequencies, num_documents, min_bound, max_bound)
      vocabulary = {} #: Hash[Symbol, Integer]
      idf = {} #: Hash[Symbol, Float]
      vocab_index = 0

      document_frequencies.each do |term, df|
        next unless df.between?(min_bound, max_bound)

        vocabulary[term] = vocab_index
        vocab_index += 1
        # IDF: log((N + 1) / (df + 1)) + 1
        idf[term] = Math.log((num_documents + 1).to_f / (df + 1)) + 1
      end

      [vocabulary, idf]
    end

    # @rbs (Integer, Hash[Symbol, Integer], Integer, Integer) -> void
    def check_tfidf_fit(num_documents, document_frequencies, min_bound, max_bound)
      before = {
        document_count: num_documents,
        document_frequencies: document_frequencies,
        min_df_bound: min_bound,
        max_df_bound: max_bound
      }.freeze
      after = {
        fitted: @fitted,
        dirty: @dirty,
        num_documents: @num_documents,
        vocabulary: @vocabulary,
        idf: @idf
      }.freeze
      Contracts::TFIDFChecker.new.check_fit_transition(before, after)
      nil
    end

    # @rbs (Hash[Symbol, Float], Hash[Symbol, Integer]) -> void
    def check_tfidf_transform(vector, vocabulary)
      Contracts::TFIDFChecker.new.check_transform_result({ vector: vector, vocabulary: vocabulary }.freeze)
      nil
    end

    # @rbs (Integer | Float, String) -> void
    def validate_df!(value, name)
      raise ArgumentError, "#{name} must be an Integer or Float" unless value.is_a?(Float) || value.is_a?(Integer)
      raise ArgumentError, "#{name} must be between 0.0 and 1.0" if value.is_a?(Float) && !value.between?(0.0, 1.0)
      raise ArgumentError, "#{name} must be non-negative" if value.is_a?(Integer) && value.negative?
    end

    # @rbs (Array[Integer]) -> void
    def validate_ngram_range!(range)
      raise ArgumentError, 'ngram_range must be an array of two integers' unless range.is_a?(Array) && range.size == 2
      raise ArgumentError, 'ngram_range values must be positive integers' unless range.all?(Integer) && range.all?(&:positive?)
      raise ArgumentError, 'ngram_range[0] must be <= ngram_range[1]' if range[0] > range[1]
    end

    # @rbs (Hash[String, untyped]) -> Hash[Symbol, untyped]
    def self.symbolize_keys(hash)
      hash.transform_keys(&:to_sym)
    end
    private_class_method :symbolize_keys
  end
end
