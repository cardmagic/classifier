# rbs_inline: enabled

# Author::    David Fayram  (mailto:dfayram@lensmen.net)
# Copyright:: Copyright (c) 2005 David Fayram II
# License::   LGPL

module Classifier
  class LSI
    # Backend options: :native, :ruby
    # @rbs @backend: Symbol
    @backend = :ruby

    class << self
      # @rbs @backend: Symbol
      attr_accessor :backend

      # Check if using native C extension
      # @rbs () -> bool
      def native_available?
        backend == :native
      end

      # Get the Vector class for the current backend
      # @rbs () -> Class
      def vector_class
        backend == :native ? Classifier::Linalg::Vector : ::Vector
      end

      # Get the Matrix class for the current backend
      # @rbs () -> Class
      def matrix_class
        backend == :native ? Classifier::Linalg::Matrix : ::Matrix
      end
    end
  end
end

# Backend detection: native extension > pure Ruby
# Set NATIVE_VECTOR=true to force pure Ruby implementation

begin
  raise LoadError if ENV['NATIVE_VECTOR'] == 'true'

  require 'classifier/classifier_ext'
  Classifier::LSI.backend = :native
rescue LoadError
  # Fall back to pure Ruby implementation
  unless ENV['SUPPRESS_LSI_WARNING'] == 'true'
    warn 'Notice: for 5-10x faster LSI, install the classifier gem with native extensions. ' \
         'Set SUPPRESS_LSI_WARNING=true to hide this.'
  end
  Classifier::LSI.backend = :ruby
  require 'classifier/extensions/vector'
end

require 'json'
require 'mutex_m'
require 'classifier/lsi/word_list'
require 'classifier/lsi/content_node'
require 'classifier/lsi/summary'
require 'classifier/lsi/index_math'
require 'classifier/lsi/incremental_svd'

module Classifier
  # This class implements a Latent Semantic Indexer, which can search, classify and cluster
  # data based on underlying semantic relations. For more information on the algorithms used,
  # please consult Wikipedia[http://en.wikipedia.org/wiki/Latent_Semantic_Indexing].
  class LSI
    include IndexMath
    include Mutex_m
    include LockedSave
    include Streaming

    # @rbs @auto_rebuild: bool
    # @rbs @word_list: WordList
    # @rbs @items: Hash[untyped, ContentNode]
    # @rbs @version: Integer
    # @rbs @built_at_version: Integer
    # @rbs @singular_values: Array[Float]?
    # @rbs @dirty: bool
    # @rbs @storage: Storage::Base?
    # @rbs @incremental_mode: bool
    # @rbs @u_matrix: Matrix?
    # @rbs @max_rank: Integer
    # @rbs @initial_vocab_size: Integer?
    # @rbs @min_word_length: Integer
    # @rbs @projection: untyped
    # @rbs @postings: Array[[Array[Integer], Array[Float]]]?
    # @rbs @vote: Symbol
    # @rbs @vote_neighbors: Integer
    # @rbs @tokenizer: untyped
    # @rbs @batch_depth: Integer?
    # @rbs @build_after_batch: bool?

    attr_reader :word_list, :singular_values

    # The custom tokenizer, or nil for the built-in String#clean_word_hash pipeline.
    attr_reader :tokenizer #: untyped
    attr_accessor :auto_rebuild, :storage

    # Default maximum rank for incremental SVD
    DEFAULT_MAX_RANK = 100

    # How #classify, #vote, and #classify_with_confidence combine neighbors.
    # :nearest sums the cosine similarity of the closest vote_neighbors items.
    # :sum is the rule in 2.7.2 and earlier: it sums the raw similarity of every item
    # inside the cutoff window, so the category with the most items tends to win.
    VOTE_RULES = %i[nearest sum].freeze

    # Number of nearest neighbors the :nearest vote counts.
    DEFAULT_VOTE_NEIGHBORS = 3

    # Create a fresh index.
    # If you want to call #build_index manually, use
    #      Classifier::LSI.new auto_rebuild: false
    #
    # For incremental SVD mode (adds documents without full rebuild):
    #      Classifier::LSI.new incremental: true, max_rank: 100
    #
    # Classification votes with the nearest vote_neighbors items by default.
    # To restore the voting rule of 2.7.2 and earlier:
    #      Classifier::LSI.new vote: :sum
    #
    # To split text into terms another way (min_word_length is then ignored):
    #      Classifier::LSI.new tokenizer: Classifier::Tokenizer::NGram.new(range: [1, 2])
    #
    # @rbs (?Hash[Symbol, untyped]) -> void
    def initialize(options = {})
      super()
      @tokenizer = Tokenizer.validate!(options[:tokenizer])
      @auto_rebuild = true unless options[:auto_rebuild] == false
      @word_list = WordList.new
      @items = {}
      @version = 0
      @built_at_version = -1
      @dirty = false
      @storage = nil

      # Incremental SVD settings
      @incremental_mode = options[:incremental] == true
      @max_rank = validated_max_rank(options.fetch(:max_rank, DEFAULT_MAX_RANK))
      @u_matrix = nil
      @initial_vocab_size = nil
      @min_word_length = options[:min_word_length] || Classifier.config.min_word_length
      @vote = validated_vote_rule(options.fetch(:vote, :nearest))
      @vote_neighbors = validated_vote_neighbors(options.fetch(:vote_neighbors, DEFAULT_VOTE_NEIGHBORS))
    end

    # The voting rule (:nearest or :sum) used by #classify, #vote, and
    # #classify_with_confidence.
    # @rbs () -> Symbol
    def vote_rule = @vote

    # How many nearest items the :nearest vote counts.
    attr_reader :vote_neighbors #: Integer

    # Returns true if the index needs to be rebuilt.  The index needs
    # to be built after all informaton is added, but before you start
    # using it for search, classification and cluster detection.
    #
    # @rbs () -> bool
    def needs_rebuild?
      synchronize { (@items.keys.size > 1) && (@version != @built_at_version) }
    end

    # @rbs () -> Array[Hash[Symbol, untyped]]?
    def singular_value_spectrum
      return nil unless @singular_values

      total = @singular_values.sum
      return nil if total.zero?

      cumulative = 0.0
      @singular_values.map.with_index do |value, i|
        cumulative += value
        {
          dimension: i,
          value: value,
          percentage: value / total,
          cumulative_percentage: cumulative / total
        }
      end
    end

    # Returns true if incremental mode is enabled and active.
    # Incremental mode becomes active after the first build_index call.
    #
    # @rbs () -> bool
    def incremental_enabled?
      @incremental_mode && !@u_matrix.nil?
    end

    # Returns the current rank of the incremental SVD (number of singular values kept).
    # Returns nil if incremental mode is not active.
    #
    # @rbs () -> Integer?
    def current_rank
      @singular_values&.count(&:positive?)
    end

    # Disables incremental mode. Subsequent adds will trigger full rebuilds.
    #
    # @rbs () -> void
    def disable_incremental_mode!
      synchronize do
        expand_to_term_space(@items.values) if incremental_enabled?
        drop_incremental_state
      end
    end

    # Enables incremental mode with optional max_rank setting.
    # The next build_index call will store the U matrix for incremental updates.
    #
    # @rbs (?max_rank: Integer) -> void
    def enable_incremental_mode!(max_rank: DEFAULT_MAX_RANK)
      validated = validated_max_rank(max_rank)
      synchronize do
        @max_rank = validated
        @incremental_mode = true
      end
    end

    # Adds items to the index using hash-style syntax.
    # The hash keys are categories, and values are items (or arrays of items).
    #
    # For example:
    #   lsi = Classifier::LSI.new
    #   lsi.add("Dog" => "Dogs are loyal pets")
    #   lsi.add("Cat" => "Cats are independent")
    #   lsi.add(Bird: "Birds can fly")  # Symbol keys work too
    #
    # Multiple items with the same category:
    #   lsi.add("Dog" => ["Dogs are loyal", "Puppies are cute"])
    #
    # Batch operations with multiple categories:
    #   lsi.add(
    #     "Dog" => ["Dogs are loyal", "Puppies are cute"],
    #     "Cat" => ["Cats are independent", "Kittens are playful"]
    #   )
    #
    # @rbs (**untyped items) -> void
    def add(**items)
      items.each do |category, value|
        Array(value).each { |doc| add_item(doc, category.to_s) }
      end
    end

    # Adds an item to the index. item is assumed to be a string, but
    # any item may be indexed so long as it responds to #to_s or if
    # you provide an optional block explaining how the indexer can
    # fetch fresh string data. This optional block is passed the item,
    # so the item may only be a reference to a URL or file name.
    #
    # @deprecated Use {#add} instead for clearer hash-style syntax.
    #
    # For example:
    #   lsi = Classifier::LSI.new
    #   lsi.add_item "This is just plain text"
    #   lsi.add_item "/home/me/filename.txt" { |x| File.read x }
    #   ar = ActiveRecordObject.find( :all )
    #   lsi.add_item ar, *ar.categories { |x| ar.content }
    #
    # @rbs (String, *String | Symbol) ?{ (String) -> String } -> void
    def add_item(item, *categories, &)
      clean_word_hash = extract_item_word_hash(item, &)
      needs_rebuild = synchronize do
        before = Trustmark.enabled? ? lsi_item_before_snapshot(:add, item) : nil
        replaced = @items.key?(item)
        node = ContentNode.new(clean_word_hash, *categories)
        @items[item] = node
        @version += 1
        @dirty = true
        check_lsi_item_transition(before, item) if before
        next rebuild_for_replaced_incremental_item? if replaced && @u_matrix
        next apply_incremental_update_unlocked?(node, clean_word_hash) && build_before_batch_end? if @incremental_mode && @u_matrix

        @auto_rebuild && !@batch_depth.to_i.positive?
      end

      build_index if needs_rebuild
    end

    # A less flexible shorthand for add_item that assumes
    # you are passing in a string with no categorries. item
    # will be duck typed via to_s .
    #
    # @rbs (String) -> void
    def <<(item)
      add_item(item)
    end

    # Returns the categories for a given indexed items. You are free to add and remove
    # items from this as you see fit. It does not invalide an index to change its categories.
    #
    # @rbs (String) -> Array[String | Symbol]
    def categories_for(item)
      synchronize do
        return [] unless @items[item]

        @items[item].categories
      end
    end

    # Removes an item from the database, if it is indexed.
    #
    # @rbs (String) -> void
    def remove_item(item)
      removed = synchronize do
        before = Trustmark.enabled? ? lsi_item_before_snapshot(:remove, item) : nil
        was_removed = if @items.key?(item)
                        @items.delete(item)
                        @version += 1
                        @dirty = true
                        invalidate_incremental_basis_unlocked
                        true
                      else
                        false
                      end
        check_lsi_item_transition(before, item) if before
        was_removed
      end
      build_index if removed && @auto_rebuild && !batching?
    end

    # Returns an array of items that are indexed.
    # @rbs () -> Array[untyped]
    def items
      synchronize { @items.keys }
    end

    # This function rebuilds the index if needs_rebuild? returns true.
    # For very large document spaces, this indexing operation may take some
    # time to complete, so it may be wise to place the operation in another
    # thread.
    #
    # As a rule, indexing will be fairly swift on modern machines until
    # you have well over 500 documents indexed, or have an incredibly diverse
    # vocabulary for your documents.
    #
    # The optional parameter "cutoff" is a tuning parameter. When the index is
    # built, a certain number of s-values are discarded from the system. The
    # cutoff parameter tells the indexer how many of these values to keep.
    # A value of 1 for cutoff means that no semantic analysis will take place,
    # turning the LSI class into a simple vector search engine.
    #
    # @rbs (?Float, ?force: bool) -> void
    def build_index(cutoff = 0.75, force: false)
      validate_cutoff!(cutoff)

      synchronize do
        return unless force || needs_rebuild_unlocked?

        make_word_list
        @projection = nil
        @postings = nil

        doc_list = @items.values
        build_sparse_index(doc_list, cutoff) if self.class.native_available? && !@incremental_mode
        build_dense_index(doc_list, cutoff) unless @projection
        @built_at_version = @version
        check_lsi_index_build if Trustmark.enabled?
      end
    end

    # This method returns max_chunks entries, ordered by their average semantic rating.
    # Essentially, the average distance of each entry from all other entries is calculated,
    # the highest are returned.
    #
    # This can be used to build a summary service, or to provide more information about
    # your dataset's general content. For example, if you were to use categorize on the
    # results of this data, you could gather information on what your dataset is generally
    # about.
    #
    # @rbs (?Integer) -> Array[String]
    def highest_relative_content(max_chunks = 10)
      raise ArgumentError, "max_chunks must not be negative, got #{max_chunks}" if max_chunks.negative?
      return [] if max_chunks.zero?

      synchronize do
        return [] if needs_rebuild_unlocked?

        avg_density = {}
        @items.each_key { |x| avg_density[x] = proximity_array_for_content_unlocked(x).sum { |pair| pair[1] } }

        stable_sort_by(avg_density.keys) { |x| avg_density[x] }.reverse.first(max_chunks)
      end
    end

    # This function is the primitive that find_related and classify
    # build upon. It returns an array of 2-element arrays. The first element
    # of this array is a document, and the second is its "score", defining
    # how "close" it is to other indexed items.
    #
    # These values are somewhat arbitrary, having to do with the vector space
    # created by your content, so the magnitude is interpretable but not always
    # meaningful between indexes.
    #
    # The parameter doc is the content to compare. If that content is not
    # indexed, you can pass an optional block to define how to create the
    # text data. See add_item for examples of how this works.
    #
    # @rbs (String) ?{ (String) -> String } -> Array[[String, Float]]
    def proximity_array_for_content(doc, &block)
      synchronize { proximity_array_for_content_unlocked(doc, &block) }
    end

    # Similar to proximity_array_for_content, this function takes similar
    # arguments and returns a similar array. However, it uses the normalized
    # calculated vectors instead of their full versions. This is useful when
    # you're trying to perform operations on content that is much smaller than
    # the text you're working with. search uses this primitive.
    #
    # @rbs (String) ?{ (String) -> String } -> Array[[String, Float]]
    def proximity_norms_for_content(doc, &block)
      synchronize { proximity_norms_for_content_unlocked(doc, &block) }
    end

    # This function allows for text-based search of your index. Unlike other functions
    # like find_related and classify, search only takes short strings. It will also ignore
    # factors like repeated words. It is best for short, google-like search terms.
    # A search will first priortize lexical relationships, then semantic ones.
    #
    # While this may seem backwards compared to the other functions that LSI supports,
    # it is actually the same algorithm, just applied on a smaller document.
    #
    # @rbs (String, ?Integer) -> Array[String]
    def search(string, max_nearest = 3)
      synchronize do
        return [] if needs_rebuild_unlocked?

        carry = proximity_norms_for_content_unlocked(string)
        result = carry.collect { |x| x[0] }
        result[0..(max_nearest - 1)]
      end
    end

    # This function takes content and finds other documents
    # that are semantically "close", returning an array of documents sorted
    # from most to least relavant.
    # max_nearest specifies the number of documents to return. A value of
    # 0 means that it returns all the indexed documents, sorted by relavence.
    #
    # This is particularly useful for identifing clusters in your document space.
    # For example you may want to identify several "What's Related" items for weblog
    # articles, or find paragraphs that relate to each other in an essay.
    #
    # @rbs (String, ?Integer) ?{ (String) -> String } -> Array[String]
    def find_related(doc, max_nearest = 3, &block)
      synchronize do
        carry =
          proximity_array_for_content_unlocked(doc, &block).reject { |pair| pair[0] == doc }
        result = carry.collect { |x| x[0] }
        result[0..(max_nearest - 1)]
      end
    end

    # This function uses a voting system to categorize documents, based on
    # the categories of other documents. It uses the same logic as the
    # find_related function to find related documents, then returns the
    # most obvious category from this list.
    #
    # With the default vote: :nearest, the vote_neighbors most similar items
    # (by cosine similarity, capped at the top cutoff fraction of the index)
    # each add their similarity to their categories. With vote: :sum, every
    # item in the top cutoff fraction adds its raw similarity, as in 2.7.2 and earlier.
    #
    # @rbs (String, ?Float) ?{ (String) -> String } -> String | Symbol
    def classify(doc, cutoff = 0.30, &block)
      validate_cutoff!(cutoff)

      synchronize do
        votes = vote_unlocked(doc, cutoff, &block)

        ranking = stable_sort_by(votes.keys) { |x| votes[x] }
        ranking[-1]
      end
    end

    # @rbs (String, ?Float) ?{ (String) -> String } -> Hash[String | Symbol, Float]
    def vote(doc, cutoff = 0.30, &block)
      validate_cutoff!(cutoff)

      synchronize { vote_unlocked(doc, cutoff, &block) }
    end

    # Returns the same category as classify() but also returns
    # a confidence value derived from the vote share that the
    # winning category got.
    #
    # e.g.
    # category,confidence = classify_with_confidence(doc)
    # if confidence < 0.3
    #   category = nil
    # end
    #
    # See classify() for argument docs
    # @rbs (String, ?Float) ?{ (String) -> String } -> [String | Symbol | nil, Float?]
    def classify_with_confidence(doc, cutoff = 0.30, &block)
      validate_cutoff!(cutoff)

      synchronize do
        votes = vote_unlocked(doc, cutoff, &block)
        votes_sum = votes.values.sum
        return [nil, nil] if votes_sum.zero?

        ranking = stable_sort_by(votes.keys) { |x| votes[x] }
        winner = ranking[-1]
        vote_share = votes[winner] / votes_sum.to_f
        [winner, vote_share]
      end
    end

    # Prototype, only works on indexed documents.
    # I have no clue if this is going to work, but in theory
    # it's supposed to.
    # @rbs (String, ?Integer) -> Array[Symbol]
    def highest_ranked_stems(doc, count = 3)
      synchronize do
        raise 'Requested stem ranking on non-indexed content!' unless @items[doc]

        arr = term_weights(@items[doc])
        top_indices = stable_sort_by(arr.each_index) { |index| -arr[index] }.first(count)
        top_indices.collect { |index| @word_list.word_for_index(index) }
      end
    end

    # Custom marshal serialization to exclude mutex state
    # @rbs () -> Array[untyped]
    def marshal_dump
      synchronize do
        data = [@auto_rebuild, @word_list, term_space_items, @version, @built_at_version, @dirty, @min_word_length,
                @projection, @postings, @vote, @vote_neighbors]
        data << @tokenizer if @tokenizer
        data
      end
    end

    # Custom marshal deserialization to recreate mutex
    # @rbs (Array[untyped]) -> void
    def marshal_load(data)
      mu_initialize
      @auto_rebuild, @word_list, @items, @version, @built_at_version, @dirty,
        @min_word_length, @projection, @postings, @vote, @vote_neighbors = data
      @vote ||= :nearest
      @vote_neighbors ||= DEFAULT_VOTE_NEIGHBORS
      @tokenizer = data[11]
      @storage = nil
    end

    # Returns a hash representation of the LSI index.
    # Only source data (word_hash, categories) is included, not computed vectors.
    # This can be converted to JSON or used directly.
    #
    # @rbs () -> untyped
    def as_json(*)
      synchronize { as_json_unlocked }
    end

    # The hash #as_json returns, built without taking the lock.
    # @rbs () -> untyped
    def as_json_unlocked
      items_data = @items.transform_values do |node|
        {
          word_hash: node.word_hash.transform_keys(&:to_s),
          categories: node.categories.map(&:to_s)
        }
      end

      {
        version: 1,
        type: 'lsi',
        auto_rebuild: @auto_rebuild,
        min_word_length: @min_word_length,
        vote: @vote.to_s,
        vote_neighbors: @vote_neighbors,
        items: items_data
      }.tap { |data| data[:tokenizer] = Tokenizer.dump(@tokenizer) if @tokenizer }
    end
    private :as_json_unlocked

    # Serializes the LSI index to a JSON string.
    # Only source data (word_hash, categories) is serialized, not computed vectors.
    # On load, the index will be rebuilt automatically.
    #
    # @rbs () -> String
    def to_json(*)
      as_json.to_json
    end

    # Vote settings stored by #as_json; files written by 2.7.2 and earlier have none.
    # @rbs (Hash[String, untyped]) -> Hash[Symbol, untyped]
    def self.vote_options(data)
      { vote: data['vote'] || :nearest, vote_neighbors: data['vote_neighbors'] || DEFAULT_VOTE_NEIGHBORS }
    end
    private_class_method :vote_options

    # Loads an LSI index from a JSON string or Hash created by #to_json or #as_json.
    # The index will be rebuilt after loading.
    #
    # @rbs (String | Hash[String, untyped]) -> LSI
    def self.from_json(json)
      data = json.is_a?(String) ? JSON.parse(json) : json
      raise ArgumentError, "Invalid classifier type: #{data['type']}" unless data['type'] == 'lsi'

      # Create instance with auto_rebuild disabled during loading
      instance = new(
        auto_rebuild: false,
        min_word_length: data['min_word_length'] || Classifier.config.min_word_length,
        tokenizer: Tokenizer.load(data['tokenizer']),
        **vote_options(data)
      )

      # Restore items (categories stay as strings, matching original storage)
      data['items'].each do |item_key, item_data|
        word_hash = item_data['word_hash'].transform_keys(&:to_sym)
        categories = item_data['categories']
        instance.instance_variable_get(:@items)[item_key] = ContentNode.new(word_hash, *categories)
        instance.instance_variable_set(:@version, instance.instance_variable_get(:@version) + 1)
      end

      # Restore auto_rebuild setting and rebuild index
      instance.auto_rebuild = data['auto_rebuild']
      instance.build_index
      instance
    end

    # Saves the LSI index to the configured storage.
    # Raises ArgumentError if no storage is configured.
    #
    # @rbs () -> void
    def save
      raise ArgumentError, 'No storage configured. Use save_to_file(path) or set storage=' unless storage

      write_snapshot { |json| storage.write(json) }
    end

    # Saves the LSI index to a file (legacy API).
    #
    # @rbs (String) -> Integer
    def save_to_file(path)
      write_snapshot { |json| File.write(path, json) }
    end

    # Reloads the LSI index from the configured storage.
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

    # Force reloads the LSI index from storage, discarding any unsaved changes.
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

    # Loads an LSI index from the configured storage.
    # The storage is set on the returned instance.
    #
    # @rbs (storage: Storage::Base) -> LSI
    def self.load(storage:)
      data = storage.read
      raise StorageError, 'No saved state found' unless data

      instance = from_json(data)
      instance.storage = storage
      instance
    end

    # Loads an LSI index from a file (legacy API).
    #
    # @rbs (String) -> LSI
    def self.load_from_file(path)
      from_json(File.read(path))
    end

    # Loads an LSI index from a checkpoint.
    #
    # @rbs (storage: Storage::Base, checkpoint_id: String) -> LSI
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

    # Trains the LSI index from an IO stream.
    # Each line in the stream is treated as a separate document.
    # Documents are added without rebuilding, then the index is rebuilt at the end.
    #
    # @example Train from a file
    #   lsi.train_from_stream(:category, File.open('corpus.txt'))
    #
    # @example With progress tracking
    #   lsi.train_from_stream(:category, io, batch_size: 500) do |progress|
    #     puts "#{progress.completed} documents processed"
    #   end
    #
    # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
    # @rbs (?(String | Symbol | nil), ?IO?, ?batch_size: Integer, **IO) { (Streaming::Progress) -> void } -> void
    def train_from_stream(category = nil, io = nil, batch_size: Streaming::DEFAULT_BATCH_SIZE, **categories, &)
      # rubocop:enable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      raise ArgumentError, 'Provide either (category, io) or keyword category: io pairs' if category.nil? && io.nil? && categories.empty?
      raise ArgumentError, 'Provide both category and io, or use keyword arguments' if [category, io].one?(&:nil?)

      pairs = category && io ? { category => io } : categories
      pairs.each_value do |io|
        raise ArgumentError, 'Stream must respond to #each_line' unless io.respond_to?(:each_line)
      end
      batching do
        pairs.each do |cat, stream|
          stream_train_category(cat, stream, batch_size:, &)
        end
      end
    end

    # Adds items to the index in batches from an array.
    # Documents are added without rebuilding, then the index is rebuilt at the end.
    #
    # @example Batch add with progress
    #   lsi.add_batch(Dog: documents, batch_size: 100) do |progress|
    #     puts "#{progress.percent}% complete"
    #   end
    #
    # @rbs (?batch_size: Integer, **Array[String]) { (Streaming::Progress) -> void } -> void
    def add_batch(batch_size: Streaming::DEFAULT_BATCH_SIZE, **items)
      batching do
        total_docs = items.values.sum { |v| Array(v).size }
        progress = Streaming::Progress.new(total: total_docs)

        items.each do |category, documents|
          Array(documents).each_slice(batch_size) do |batch|
            batch.each { |doc| add_item(doc, category.to_s) }
            progress.completed += batch.size
            progress.current_batch += 1
            yield progress if block_given?
          end
        end
      end
    end

    # Alias train_batch to add_batch for API consistency with other classifiers.
    # Note: LSI uses categories differently (items have categories, not the training call).
    #
    # @rbs (?(String | Symbol)?, ?Array[String]?, ?batch_size: Integer, **Array[String]) { (Streaming::Progress) -> void } -> void
    def train_batch(category = nil, documents = nil, batch_size: Streaming::DEFAULT_BATCH_SIZE, **categories, &)
      if category && documents
        add_batch(batch_size: batch_size, **{ category.to_sym => documents }, &)
      else
        add_batch(batch_size: batch_size, **categories, &)
      end
    end

    private

    # A copy made during a batch is not part of that batch.
    # @rbs (untyped) -> void
    def initialize_copy(_other)
      super
      @batch_depth = 0
      @build_after_batch = false
    end

    # Runs a batch add with per-item rebuilds held off, then rebuilds once
    # when the last overlapping batch ends. A count, not a flip of
    # auto_rebuild, so batches running at the same time in other threads
    # cannot leave auto_rebuild switched off.
    # @rbs [T] () { () -> T } -> T
    def batching
      counted = false
      begin
        synchronize do
          @batch_depth = @batch_depth.to_i + 1
          counted = true
        end
        yield
      ensure
        needs_build = counted && synchronize_until_done { finish_batch_unlocked? }
        build_index if needs_build
      end
    end

    # Returns true when the last overlapping batch ended and the index must be built.
    # @rbs () -> bool
    def finish_batch_unlocked?
      @batch_depth = @batch_depth.to_i - 1
      return false unless @batch_depth.zero?

      requested = @build_after_batch == true
      @build_after_batch = false
      return true if @auto_rebuild

      requested
    end

    # @rbs () -> bool
    def batching?
      synchronize { @batch_depth.to_i.positive? }
    end

    # Trains from an IO stream with a single category.
    # @rbs (String | Symbol, IO, batch_size: Integer) { (Streaming::Progress) -> void } -> void
    def stream_train_category(category, io, batch_size:)
      reader = Streaming::LineReader.new(io, batch_size: batch_size)
      total = reader.estimate_line_count
      progress = Streaming::Progress.new(total: total)

      reader.each_batch do |batch|
        batch.each { |text| add_item(text, category) }
        progress.completed += batch.size
        progress.current_batch += 1
        yield progress if block_given?
      end
    end

    # Restores LSI state from a JSON string (used by reload)
    # @rbs (String, ?reject_dirty: bool) -> void
    def restore_from_json(json, reject_dirty: false)
      data = JSON.parse(json)
      raise ArgumentError, "Invalid classifier type: #{data['type']}" unless data['type'] == 'lsi'

      tokenizer = Tokenizer.load(data['tokenizer'])
      synchronize do
        raise UnsavedChangesError, 'Unsaved changes would be lost. Call save first or use reload!' if reject_dirty && dirty?

        @tokenizer = tokenizer
        # Recreate the items
        @items = {}
        data['items'].each do |item_key, item_data|
          word_hash = item_data['word_hash'].transform_keys(&:to_sym)
          categories = item_data['categories']
          @items[item_key] = ContentNode.new(word_hash, *categories)
        end

        # Restore settings
        @auto_rebuild = data['auto_rebuild']
        @min_word_length = data['min_word_length'] || Classifier.config.min_word_length
        @vote = validated_vote_rule(data['vote'] || :nearest)
        @vote_neighbors = validated_vote_neighbors(data['vote_neighbors'] || DEFAULT_VOTE_NEIGHBORS)
        @version += 1
        @built_at_version = -1
        @word_list = WordList.new
        @u_matrix = nil
        @initial_vocab_size = nil
        @dirty = false
      end

      # Rebuild the index
      build_index
    end

    # @rbs (untyped) -> Symbol
    def validated_vote_rule(rule)
      symbol = rule.to_s.to_sym
      return symbol if VOTE_RULES.include?(symbol)

      raise ArgumentError, "vote must be one of #{VOTE_RULES.join(', ')}, got #{rule.inspect}"
    end

    # @rbs (untyped) -> Integer
    def validated_vote_neighbors(count)
      return count if count.is_a?(Integer) && count.positive?

      raise ArgumentError, "vote_neighbors must be a positive Integer, got #{count.inspect}"
    end

    # @rbs (untyped) -> Integer
    def validated_max_rank(rank)
      return DEFAULT_MAX_RANK if rank.nil?
      return rank if rank.is_a?(Integer) && rank.positive?
      return rank.to_i if rank.is_a?(Float) && rank.finite? && rank.positive? && rank == rank.to_i

      raise ArgumentError, "max_rank must be a positive Integer, got #{rank.inspect}"
    end

    # @rbs (Float) -> void
    def validate_cutoff!(cutoff)
      return if cutoff.positive? && cutoff < 1

      raise ArgumentError, "cutoff must be between 0 and 1 (exclusive), got #{cutoff}"
    end

    # Assigns LSI vectors using native C extension
    # @rbs (untyped, Array[ContentNode]) -> void
    def assign_native_ext_lsi_vectors(ntdm, doc_list)
      ntdm.size[1].times do |col|
        vec = self.class.vector_class.alloc(ntdm.column(col).to_a).row
        doc_list[col].lsi_vector = vec
        doc_list[col].lsi_norm = vec.normalize
      end
    end

    # Assigns LSI vectors using pure Ruby Matrix
    # @rbs (untyped, Array[ContentNode]) -> void
    def assign_ruby_lsi_vectors(ntdm, doc_list)
      ntdm.column_size.times do |col|
        next unless doc_list[col]

        column = ntdm.column(col)
        next unless column

        doc_list[col].lsi_vector = column
        doc_list[col].lsi_norm = column.normalize
      end
    end

    # Unlocked version of needs_rebuild? for internal use when lock is already held
    # @rbs () -> bool
    def needs_rebuild_unlocked?
      (@items.keys.size > 1) && (@version != @built_at_version)
    end

    # Unlocked version of proximity_array_for_content for internal use
    # @rbs (String) ?{ (String) -> String } -> Array[[String, Float]]
    def proximity_array_for_content_unlocked(doc, &)
      return [] if needs_rebuild_unlocked?
      return @items.keys.map { |item| [item, 1.0] } if @items.size == 1

      content_node = node_for_content_unlocked(doc, &)
      result =
        @items.keys.collect do |item|
          val = if self.class.native_available?
                  content_node.search_vector * @items[item].search_vector
                else
                  (Matrix[content_node.search_vector] * @items[item].search_vector)[0]
                end
          [item, val]
        end
      sorted = stable_sort_by(result) { |x| x[1] }.reverse
      check_lsi_proximity(sorted) if Trustmark.enabled?
      sorted
    end

    # Unlocked version of proximity_norms_for_content for internal use
    # @rbs (String) ?{ (String) -> String } -> Array[[String, Float]]
    def proximity_norms_for_content_unlocked(doc, &)
      return [] if needs_rebuild_unlocked?
      return @items.keys.map { |item| [item, 1.0] } if @items.size == 1

      content_node = node_for_content_unlocked(doc, &)
      result =
        @items.keys.collect do |item|
          val = if self.class.native_available?
                  content_node.search_norm * @items[item].search_norm
                else
                  (Matrix[content_node.search_norm] * @items[item].search_norm)[0]
                end
          [item, val]
        end
      sorted = stable_sort_by(result) { |x| x[1] }.reverse
      check_lsi_proximity(sorted) if Trustmark.enabled?
      sorted
    end

    # Unlocked version of vote for internal use
    # @rbs (String, ?Float) ?{ (String) -> String } -> Hash[String | Symbol, Float]
    def vote_unlocked(doc, cutoff = 0.30, &)
      return sum_vote_unlocked(doc, cutoff, &) if @vote == :sum

      votes = {}
      nearest_items_unlocked(doc, cutoff, &).each do |item, similarity|
        @items[item].categories.each do |category|
          votes[category] ||= 0.0
          votes[category] += [similarity, 0.0].max
        end
      end
      votes
    end

    # Items that vote under :nearest, most similar first, with their cosine
    # similarity. Cosine scores equal to 9 decimal places (as in a rank-1
    # index, where every item points the same way) are ordered by raw
    # similarity, so float noise does not pick the winner. Like the :sum rule,
    # a cutoff window that rounds to zero items uses the whole index, and a
    # one-item index (which build_index leaves without vectors) returns that
    # item with similarity 1.0.
    # @rbs (String, Float) ?{ (String) -> String } -> Array[[untyped, Float]]
    def nearest_items_unlocked(doc, cutoff, &)
      return [] if @items.empty?
      return proximity_array_for_content_unlocked(doc, &) if @items.size == 1
      return [] if needs_rebuild_unlocked?

      window = effective_vote_window((@items.size * cutoff).round, @items.size)
      limit = bounded_vote_limit(bounded_vote_limit(window, @items.size), @vote_neighbors)
      query = node_for_content_unlocked(doc, &)
      scored = @items.map do |item, node|
        [item, dot_product(query.search_norm, node.search_norm), dot_product(query.search_vector, node.search_vector)]
      end
      stable_sort_by(scored) { |_, cosine, raw| [-cosine.round(9), -raw] }
        .first(limit)
        .map { |item, cosine, _| [item, cosine] }
    end

    # Sorts like sort_by, but keeps the order of elements with equal keys.
    # sort_by does not promise that, and its order for them differs by platform.
    # @rbs [T] (Enumerable[T]) { (T) -> untyped } -> Array[T]
    def stable_sort_by(elements, &)
      groups = elements.group_by(&)
      groups.keys.sort.flat_map { |key| groups[key] }
    end

    # @rbs (untyped, untyped) -> Float
    def dot_product(left, right)
      self.class.native_available? ? left * right : (Matrix[left] * right)[0]
    end

    # The vote in 2.7.2 and earlier: raw similarity summed over the whole cutoff window.
    # @rbs (String, Float) ?{ (String) -> String } -> Hash[String | Symbol, Float]
    def sum_vote_unlocked(doc, cutoff, &)
      icutoff = (@items.size * cutoff).round
      carry = proximity_array_for_content_unlocked(doc, &)
      carry = carry[0..(icutoff - 1)]
      votes = {}
      carry.each do |pair|
        categories = @items[pair[0]].categories
        categories.each do |category|
          votes[category] ||= 0.0
          votes[category] += pair[1]
        end
      end
      votes
    end

    # Unlocked version of node_for_content for internal use.
    # @rbs (String) ?{ (String) -> String } -> ContentNode
    def node_for_content_unlocked(item, &block)
      return @items[item] if @items[item]

      clean_word_hash =
        if @tokenizer
          Tokenizer.term_counts(@tokenizer, block ? block.call(item) : item.to_s)
        elsif block
          block.call(item).clean_word_hash(@min_word_length)
        else
          item.to_s.clean_word_hash(@min_word_length)
        end
      cn = ContentNode.new(clean_word_hash, &block)
      return project_query(cn) if @projection && !needs_rebuild_unlocked?

      cn.raw_vector_with(@word_list) unless needs_rebuild_unlocked?
      assign_lsi_vector_incremental(cn) if incremental_enabled?
      cn
    end

    # @rbs (Array[ContentNode], Float) -> void
    def build_sparse_index(doc_list, cutoff)
      sparse_docs = doc_list.map { |node| node.sparse_raw_vector_with(@word_list) }
      singular_values, eigenvectors = document_singular_values(sparse_docs)
      kept = kept_singular_indices(singular_values, cutoff)
      basis = usable_singular_indices(singular_values, kept)
      return if basis.empty?

      scales = singular_values.values_at(*basis)
      @singular_values = singular_values.values_at(*kept)
      assign_reduced_vectors(doc_list, eigenvectors.scaled_rows(basis, scales))
      @projection = eigenvectors.scaled_rows(basis, scales.map { |value| 1.0 / value })
      @postings = build_postings(sparse_docs)
    end

    # @rbs (Array[ContentNode], Float) -> void
    def build_dense_index(doc_list, cutoff)
      ntdm, u_mat = build_reduced_matrix_with_u(dense_term_document_matrix(doc_list), cutoff)
      return store_incremental_basis(u_mat) if @incremental_mode
      return assign_native_ext_lsi_vectors(ntdm, doc_list) if self.class.native_available?

      assign_ruby_lsi_vectors(ntdm, doc_list)
    end

    # @rbs (Array[ContentNode]) -> untyped
    def dense_term_document_matrix(doc_list)
      tda = doc_list.collect { |node| node.raw_vector_with(@word_list) }
      return Matrix.rows(tda).trans unless self.class.native_available?

      tda_arrays = tda.map { |v| v.respond_to?(:to_a) ? v.to_a : v }
      self.class.matrix_class.alloc(*tda_arrays).trans
    end

    # @rbs (Matrix) -> void
    def store_incremental_basis(u_mat)
      @u_matrix = u_mat
      @initial_vocab_size = @word_list.size
      reproject_all_documents
    end

    # @rbs (Array[[Array[Integer], Array[Float]]]) -> [Array[Float], untyped]
    def document_singular_values(sparse_docs)
      gram = self.class.matrix_class.sparse_gram(sparse_docs.map(&:first), sparse_docs.map(&:last))
      eigenvalues, eigenvectors = gram.symmetric_eigen
      rank = max_svd_rank(@word_list.size, sparse_docs.size)
      [eigenvalues.first(rank).map { |value| Math.sqrt([value, 0.0].max) }, eigenvectors]
    end

    # @rbs (Array[Float], Float) -> Array[Integer]
    def kept_singular_indices(singular_values, cutoff)
      return [] if singular_values.empty?

      kept = positive_cutoff_count((singular_values.size * cutoff).round)
      threshold = singular_values[bounded_cutoff_index(kept, singular_values.size)]
      singular_values.each_index.select { |index| singular_values[index] >= threshold }
    end

    # @rbs (Array[Float], Array[Integer]) -> Array[Integer]
    def usable_singular_indices(singular_values, kept)
      tolerance = singular_values.first.to_f * singular_values.size * Float::EPSILON
      kept.select { |index| singular_values[index] > tolerance }
    end

    # @rbs (Array[ContentNode], untyped) -> void
    def assign_reduced_vectors(doc_list, document_matrix)
      doc_list.each_with_index do |node, column|
        vector = document_matrix.column(column).row
        node.lsi_vector = vector
        node.lsi_norm = vector.normalize
      end
    end

    # @rbs (Array[[Array[Integer], Array[Float]]]) -> Array[[Array[Integer], Array[Float]]]
    def build_postings(sparse_docs)
      postings = Array.new(@word_list.size) { [[], []] }
      sparse_docs.each_with_index do |(indices, values), document|
        indices.each_with_index do |term, position|
          postings[term][0] << document
          postings[term][1] << values[position]
        end
      end
      postings
    end

    # @rbs (ContentNode) -> ContentNode
    def project_query(node)
      indices, values = node.sparse_raw_vector_with(@word_list)
      document_scores = Array.new(@projection.column_size, 0.0)
      indices.each_with_index do |term, position|
        documents, weights = @postings[term]
        weight = values[position]
        documents.each_with_index { |document, offset| document_scores[document] += weight * weights[offset] }
      end
      projected = (@projection * self.class.vector_class.alloc(document_scores)).row
      raw_magnitude = Math.sqrt(values.sum { |value| value * value })
      node.lsi_vector = projected
      node.lsi_norm = raw_magnitude.positive? ? projected * (1.0 / raw_magnitude) : projected
      node
    end

    # @rbs (ContentNode) -> Array[Float]
    def term_weights(node)
      return reconstructed_term_weights(node) if @projection

      u_matrix = @u_matrix
      return node.lsi_vector.to_a unless @incremental_mode && u_matrix

      (u_matrix * Vector[*node.lsi_vector.to_a]).to_a
    end

    # @rbs (ContentNode) -> Array[Float]
    def reconstructed_term_weights(node)
      document_weights = (@projection.trans * node.lsi_vector).to_a
      @postings.map do |documents, weights|
        documents.each_with_index.sum { |document, offset| weights[offset] * document_weights[document] }
      end
    end

    # @rbs (untyped, ?Float) -> untyped
    def build_reduced_matrix(matrix, cutoff = 0.75)
      result, _u = build_reduced_matrix_with_u(matrix, cutoff)
      result
    end

    # Builds reduced matrix and returns both the result and the U matrix.
    # U matrix is needed for incremental SVD updates.
    # @rbs (untyped, ?Float) -> [untyped, Matrix]
    def build_reduced_matrix_with_u(matrix, cutoff = 0.75)
      u, v, s = matrix.SV_decomp

      all_singular_values = s.sort.reverse
      kept = positive_cutoff_count((s.size * cutoff).round)
      s_cutoff_index = s.size.positive? ? bounded_cutoff_index(kept, s.size) : 0
      s_cutoff = all_singular_values[s_cutoff_index]

      kept_indices = []
      kept_singular_values = []
      s.size.times do |ord|
        if s[ord] >= s_cutoff
          kept_indices << ord
          kept_singular_values << s[ord]
        else
          s[ord] = 0.0
        end
      end

      @singular_values = kept_singular_values.sort.reverse
      result = u * self.class.matrix_class.diag(s) * v.trans
      result = result.trans if result.row_size != matrix.row_size
      term_basis = matrix.row_size >= matrix.column_size ? u : v
      u_reduced = extract_reduced_u(term_basis, kept_indices, s, matrix.row_size)

      [result, u_reduced]
    end

    # Extracts columns from U corresponding to kept singular values.
    # Columns are sorted by descending singular value to match @singular_values order.
    # rubocop:disable Naming/MethodParameterName
    # @rbs (untyped, Array[Integer], Array[Float], Integer) -> Matrix
    def extract_reduced_u(u, kept_indices, singular_values, term_count)
      return Matrix.empty(term_count, 0) if kept_indices.empty?

      sorted_indices = kept_indices.sort_by { |i| -singular_values[i] }

      if u.respond_to?(:to_ruby_matrix)
        u = u.to_ruby_matrix
      elsif !u.is_a?(::Matrix)
        rows = u.row_size.times.map do |i|
          sorted_indices.map { |j| u[i, j] }
        end
        return Matrix.rows(rows)
      end

      cols = sorted_indices.map { |i| u.column(i).to_a }
      Matrix.columns(cols)
    end
    # rubocop:enable Naming/MethodParameterName

    # @rbs () -> void
    def make_word_list
      @word_list = WordList.new
      @items.each_value do |node|
        node.word_hash.each_key { |key| @word_list.add_word key }
      end
    end

    # Returns true when vocabulary growth exceeds the threshold and a full rebuild is required.
    # @rbs (ContentNode, Hash[Symbol, Integer]) -> bool
    def apply_incremental_update_unlocked?(node, word_hash)
      before = Trustmark.enabled? ? lsi_incremental_before_snapshot : nil
      max_rank = @max_rank
      if vocabulary_growth_exceeds_threshold?(word_hash)
        expand_to_term_space(@items.values)
        drop_incremental_state
        check_lsi_incremental_update(before, fell_back: true, max_rank: max_rank)
        return true
      end

      extend_vocabulary_for_incremental(word_hash)
      raw_vector = Vector[*node.raw_vector_with(@word_list).to_a]
      @u_matrix, @singular_values = IncrementalSVD.update(@u_matrix, @singular_values, raw_vector, max_rank: max_rank)
      reproject_all_documents
      @built_at_version = @version
      check_lsi_incremental_update(before, fell_back: false, max_rank: max_rank)
      false
    end

    # @rbs (untyped) ?{ (untyped) -> String } -> Hash[Symbol, Integer]
    def extract_item_word_hash(item, &block)
      text = block ? block.call(item) : item.to_s
      return Tokenizer.term_counts(@tokenizer, text) if @tokenizer

      text.clean_word_hash(@min_word_length)
    end

    # Checks if vocabulary growth would exceed threshold (20%)
    # @rbs (Hash[Symbol, Integer]) -> bool
    def vocabulary_growth_exceeds_threshold?(word_hash)
      return false unless @initial_vocab_size&.positive?

      new_words = word_hash.keys.count { |w| @word_list[w].nil? }
      growth_ratio = new_words.to_f / @initial_vocab_size
      growth_ratio > 0.2
    end

    # Extends vocabulary and U matrix for new words.
    # @rbs (Hash[Symbol, Integer]) -> void
    def extend_vocabulary_for_incremental(word_hash)
      new_words = word_hash.keys.select { |w| @word_list[w].nil? }
      return if new_words.empty?

      new_words.each { |word| @word_list.add_word(word) }
      extend_u_matrix(new_words.size)
    end

    # Extends U matrix with zero rows for new vocabulary terms.
    # @rbs (Integer) -> void
    def extend_u_matrix(num_new_rows)
      return if num_new_rows.zero? || @u_matrix.nil?

      if self.class.native_available? && @u_matrix.is_a?(self.class.matrix_class)
        new_rows = self.class.matrix_class.zeros(num_new_rows, @u_matrix.column_size)
        @u_matrix = self.class.matrix_class.vstack(@u_matrix, new_rows)
      else
        new_rows = Matrix.zero(num_new_rows, @u_matrix.column_size)
        @u_matrix = Matrix.vstack(@u_matrix, new_rows)
      end
    end

    # Re-projects all documents onto the current U matrix
    # Called when rank grows to ensure consistent LSI vector sizes
    # Uses native batch_project for performance when available
    # @rbs () -> void
    def reproject_all_documents
      return unless @u_matrix

      native_u = native_u_matrix
      return reproject_all_documents_native(native_u) if native_u

      reproject_all_documents_ruby
    end

    # Native batch re-projection using C extension.
    # @rbs (untyped) -> void
    def reproject_all_documents_native(native_u)
      nodes = @items.values
      raw_vectors = nodes.map do |node|
        raw = node.raw_vector_with(@word_list)
        raw.is_a?(self.class.vector_class) ? raw : self.class.vector_class.alloc(raw.to_a)
      end

      lsi_vectors = native_u.batch_project(raw_vectors)

      nodes.each_with_index do |node, i|
        lsi_vec = lsi_vectors[i].row
        node.lsi_vector = lsi_vec
        node.lsi_norm = lsi_vec.normalize
      end
    end

    # Pure Ruby re-projection (fallback)
    # @rbs () -> void
    def reproject_all_documents_ruby
      @items.each_value do |node|
        assign_lsi_vector_incremental(node)
      end
    end

    # Assigns LSI vector to a node using projection: lsi_vec = U^T * raw_vec.
    # @rbs (ContentNode) -> void
    def assign_lsi_vector_incremental(node)
      return unless @u_matrix

      raw_vec = node.raw_vector_with(@word_list)
      raw_vector = Vector[*raw_vec.to_a]
      store_lsi_vector(node, (@u_matrix.transpose * raw_vector).to_a)
    end

    # @rbs (ContentNode, Array[Float]) -> void
    def store_lsi_vector(node, values)
      lsi_vec = self.class.native_available? ? self.class.vector_class.alloc(values).row : Vector[*values]
      node.lsi_vector = lsi_vec
      node.lsi_norm = lsi_vec.normalize
    end

    # @rbs (Array[ContentNode]) -> void
    def expand_to_term_space(nodes)
      native_u = native_u_matrix
      nodes.each do |node|
        next unless node.lsi_vector

        store_lsi_vector(node, native_u ? (native_u * node.lsi_vector).to_a : term_weights(node))
      end
    end

    # @rbs () -> Hash[untyped, ContentNode]
    def term_space_items
      return @items unless incremental_enabled?

      copies = @items.transform_values(&:dup)
      expand_to_term_space(copies.values)
      copies
    end

    # @rbs () -> untyped
    def native_u_matrix
      u_matrix = @u_matrix
      return nil unless self.class.native_available? && u_matrix
      return nil if u_matrix.row_size.zero? || u_matrix.column_size.zero?
      return u_matrix if u_matrix.respond_to?(:batch_project)

      self.class.matrix_class.alloc(*u_matrix.to_a)
    end

    # @rbs () -> void
    def drop_incremental_state
      @incremental_mode = false
      @u_matrix = nil
      @initial_vocab_size = nil
    end

    # Expands existing document vectors back to term space before clearing the
    # incremental U basis, keeping @incremental_mode enabled for the next build.
    # @rbs () -> void
    def invalidate_incremental_basis_unlocked
      return unless @u_matrix

      expand_to_term_space(@items.values)
      @u_matrix = nil
      @initial_vocab_size = nil
    end

    # Returns true when the index must be built now.
    # @rbs () -> bool
    def rebuild_for_replaced_incremental_item?
      invalidate_incremental_basis_unlocked
      build_before_batch_end?
    end

    # Returns true outside a batch. A batch builds the index once, at its end.
    # @rbs () -> bool
    def build_before_batch_end?
      return true unless @batch_depth.to_i.positive?

      @build_after_batch = true
      false
    end

    # @rbs (Symbol, untyped) -> Hash[Symbol, untyped]
    def lsi_item_before_snapshot(action, item)
      {
        action: action,
        had_item: @items.key?(item),
        item_count: @items.size,
        version: @version,
        dirty: @dirty
      }.freeze
    end

    # @rbs (Hash[Symbol, untyped], untyped) -> void
    def check_lsi_item_transition(before, item)
      after = {
        has_item: @items.key?(item),
        item_count: @items.size,
        version: @version,
        dirty: @dirty
      }.freeze
      Contracts::LSIChecker.new.check_item_transition(before, after)
      nil
    end

    # @rbs () -> void
    def check_lsi_index_build
      sizes, finite = lsi_vector_stats
      state = {
        version: @version,
        built_at_version: @built_at_version,
        needs_rebuild: needs_rebuild_unlocked?,
        vocab_size: @word_list.size,
        item_count: @items.size,
        singular_values: @singular_values,
        projection_rows: @projection&.row_size,
        projection_cols: @projection&.column_size,
        postings_size: @postings&.size,
        u_rows: @u_matrix&.row_size,
        u_cols: @u_matrix&.column_size,
        vector_sizes: sizes,
        vectors_finite: finite
      }.freeze
      Contracts::LSIChecker.new.check_index_build(state)
      nil
    end

    # @rbs () -> Hash[Symbol, untyped]
    def lsi_incremental_before_snapshot
      { version: @version, vocab_size: @word_list.size, item_count: @items.size, u_cols: @u_matrix&.column_size }.freeze
    end

    # @rbs (Hash[Symbol, untyped]?, fell_back: bool, max_rank: Integer) -> void
    def check_lsi_incremental_update(before, fell_back:, max_rank:)
      return unless before

      sizes, finite = fell_back ? [[], true] : lsi_vector_stats
      after = {
        fell_back: fell_back,
        incremental_enabled: incremental_enabled?,
        version: @version,
        built_at_version: @built_at_version,
        vocab_size: @word_list.size,
        item_count: @items.size,
        max_rank: max_rank,
        singular_values: @singular_values,
        u_rows: @u_matrix&.row_size,
        u_cols: @u_matrix&.column_size,
        vector_sizes: sizes,
        vectors_finite: finite
      }.freeze
      Contracts::LSIChecker.new.check_incremental_update(before, after)
      nil
    end

    # @rbs (Array[[untyped, Float]]) -> void
    def check_lsi_proximity(results)
      state = {
        results: results,
        needs_rebuild: needs_rebuild_unlocked?,
        item_count: @items.size
      }.freeze
      Contracts::LSIChecker.new.check_proximity(state)
      nil
    end

    # @rbs () -> [Array[Integer?], bool]
    def lsi_vector_stats
      sizes = []
      finite = true
      @items.each_value do |node|
        vec = node.lsi_vector
        if vec.nil?
          sizes << nil
          finite = false
        else
          arr = vec.to_a
          sizes << arr.size
          finite &&= arr.all? { |value| value.is_a?(Integer) || (value.is_a?(Float) && value.finite?) }
        end
      end
      [sizes, finite]
    end
  end
end
