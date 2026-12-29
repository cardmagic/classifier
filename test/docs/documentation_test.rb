require_relative '../test_helper'
require 'yaml'
require 'classifier/keywords/cli'

# Executes the code examples published in README.md, docs/*.md, and
# skills/classifier/SKILL.md.
#
# Every assertion mirrors a value printed in the documentation. A failure here
# means the docs claim something the code no longer does. Fix the docs or the
# code, never the assertion alone.
module Docs
  # Tokenizers defined in docs/tokenizers.md, named so they can be saved.
  class PipeTokenizer
    include Classifier::Tokenizer

    def tokenize(text)
      text.downcase.split('|')
    end
  end

  class SplitTokenizer
    include Classifier::Tokenizer

    def initialize(separator: ' ')
      @separator = separator
    end

    def tokenize(text)
      text.downcase.split(@separator)
    end

    def config
      { 'separator' => @separator }
    end
  end

  # The gem-free CJK example; it always runs, so CI covers the CJK path.
  class CharacterPairTokenizer
    include Classifier::Tokenizer

    def tokenize(text)
      text.scan(/[[:alnum:]]+/).flat_map do |run|
        run.ascii_only? || run.length < 2 ? [run.downcase] : run.chars.each_cons(2).map(&:join)
      end
    end
  end

  class DocumentationTest < Minitest::Test
    def setup
      @tmpdir = Dir.mktmpdir
    end

    def teardown
      FileUtils.remove_entry(@tmpdir) if @tmpdir && File.exist?(@tmpdir)
    end

    # --- README.md and docs/bayes.md ---------------------------------------

    def test_bayes_quick_start
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train(spam: 'Buy viagra cheap pills now')
      classifier.train(spam: 'You won million dollars prize')
      classifier.train(ham: ['Meeting tomorrow at 3pm', 'Quarterly report attached'])

      assert_equal 'Spam', classifier.classify('Cheap pills!')
      assert_equal %w[Spam Ham], classifier.categories
    end

    def test_untrained_bayes_docs_match_not_fitted_behavior
      bayes_docs = File.read(File.expand_path('../../docs/bayes.md', __dir__)).gsub(/\s+/, ' ')
      configuration = File.read(File.expand_path('../../docs/configuration.md', __dir__))

      assert_raises(Classifier::NotFittedError) { Classifier::Bayes.new(:spam, :ham).classify('Cheap pills!') }
      assert_empty Classifier::Bayes.new(:spam, :ham).classify_batch([])
      assert_includes bayes_docs, 'raise `Classifier::NotFittedError` when the classifier has at least one ' \
                                  'category and no category has a training document'
      assert_includes bayes_docs, '`classify_batch` raises it for a batch with at least one text'
      assert_includes bayes_docs, 'reset with `remove_category` and `add_category`'
      assert_match(/^\| `Classifier::NotFittedError` \|[^\n]*Bayes with at least one category and no training document/,
                   configuration)
    end

    def test_not_fitted_example_names_the_recovery_for_each_model
      configuration = File.read(File.expand_path('../../docs/configuration.md', __dir__)).gsub(/\s+/, ' ')

      assert Classifier::LogisticRegression.method_defined?(:fit)
      refute Classifier::Bayes.method_defined?(:fit)
      assert_includes configuration, 'This example is for logistic regression.'
      assert_includes configuration, 'Bayes has no `fit` method. Train a Bayes with at least one document instead.'
    end

    def test_bayes_with_no_categories_does_not_raise_not_fitted
      error = assert_raises(StandardError) { Classifier::Bayes.new.classify('Cheap pills!') }

      refute_kind_of Classifier::NotFittedError, error
      assert_equal 'No classifications available', error.message
    end

    def test_bayes_classifications_are_negative_log_probabilities
      classifier = trained_bayes
      scores = classifier.classifications('Cheap pills!')

      assert_equal %w[Spam Ham], scores.keys
      assert_operator scores['Spam'], :>, scores['Ham']
      assert_operator scores['Spam'], :<, 0
    end

    def test_bayes_dynamic_training_methods
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train_spam('cheap pills')
      classifier.train_ham('meeting tomorrow')

      assert_equal 'Spam', classifier.classify('pills')
    end

    def test_bayes_category_management
      classifier = trained_bayes

      classifier.add_category(:other)

      assert_equal %w[Spam Ham Other], classifier.categories

      classifier.remove_category(:other)

      assert_equal %w[Spam Ham], classifier.categories
    end

    def test_bayes_accepts_an_array_of_categories
      assert_equal %w[Spam Ham], Classifier::Bayes.new(%i[spam ham]).categories
    end

    def test_readme_faq_does_not_name_2_7_0_as_the_latest_release
      readme = File.read(File.expand_path('../../README.md', __dir__))
      pattern = %r{<summary><strong>Is classifier or classifier-reborn more actively maintained\?</strong></summary>\n\n(.*?</details>)}m
      faq = readme[pattern, 1]

      refute_nil faq, 'maintenance FAQ is missing'
      refute_match(/released 2\.7\.0/, faq)
      assert_includes faq, 'https://rubygems.org/gems/classifier'
      assert_match(/released 2\.3\.0 on 2022-07-12/, faq)
      assert_match(/2022-10-04/, faq)
      refute_match(/2024-05-27/, faq)
    end

    # --- README.md and docs/logistic-regression.md -------------------------

    def test_logistic_regression_requires_fit_before_classify
      classifier = untrained_logistic_regression

      assert_raises(Classifier::NotFittedError) { classifier.classify('I love it!') }
      assert_raises(Classifier::NotFittedError) { classifier.probabilities('I love it!') }
    end

    def test_logistic_regression_fit_comment_matches_not_fitted_behavior
      source = File.read(File.expand_path('../../lib/classifier/logistic_regression.rb', __dir__))
      fit_docs = source[/# Fits the model to all accumulated training data\..*?def fit/m]

      refute_nil fit_docs, 'LogisticRegression#fit doc comment is missing'
      refute_match(/Called automatically during classify/, fit_docs)
      assert_match(/NotFittedError/, fit_docs)
    end

    def test_logistic_regression_quick_start
      classifier = untrained_logistic_regression
      classifier.fit

      assert_predicate classifier, :fitted?
      assert_equal 'Positive', classifier.classify('I love it!')
    end

    def test_logistic_regression_probabilities_sum_to_one
      classifier = untrained_logistic_regression
      classifier.fit
      probabilities = classifier.probabilities('I love it!')

      assert_in_delta 1.0, probabilities.values.sum
      assert_operator probabilities['Positive'], :>, probabilities['Negative']
    end

    def test_logistic_regression_weights_rank_by_absolute_value
      classifier = untrained_logistic_regression
      classifier.fit
      weights = classifier.weights('positive')

      assert_includes weights.keys, :amaz
      assert_operator weights[:love], :>, 0
      assert_operator weights[:hate], :<, 0

      magnitudes = weights.values.map(&:abs)

      assert_equal magnitudes.sort.reverse, magnitudes
    end

    def test_logistic_regression_documented_probabilities
      classifier = untrained_logistic_regression
      classifier.fit

      assert_in_delta 0.8023, classifier.probabilities('I love it!')['Positive'], 0.001
      assert_in_delta 0.7002, classifier.classifications('I love it!')['Positive'], 0.002
      assert_in_delta 0.7002, classifier.weights('positive')[:love], 0.001
    end

    def test_logistic_regression_tuning_options
      classifier = Classifier::LogisticRegression.new(
        :positive, :negative,
        learning_rate: 0.1, regularization: 0.01, max_iterations: 100, tolerance: 1e-4,
        feature_scaling: :log_normalized
      )

      assert_equal :log_normalized, classifier.feature_scaling
      assert_equal :counts, Classifier::LogisticRegression.new(:positive, :negative, feature_scaling: :counts).feature_scaling
    end

    def test_logistic_regression_weights_limit_caps_the_count
      classifier = untrained_logistic_regression
      classifier.fit

      assert_equal 3, classifier.weights('positive', limit: 3).size
    end

    def test_logistic_regression_survives_a_round_trip_without_refitting
      classifier = untrained_logistic_regression
      classifier.fit
      path = File.join(@tmpdir, 'lr.json')
      classifier.save_to_file(path)

      loaded = Classifier::LogisticRegression.load_from_file(path)

      assert_equal 'Positive', loaded.classify('I love it!')
    end

    # --- README.md and docs/lsi.md -----------------------------------------

    def test_lsi_quick_start
      lsi = Classifier::LSI.new
      lsi.add(dog: 'dog puppy canine bark fetch', cat: 'cat kitten feline meow purr')

      assert_equal 'dog', lsi.classify('My puppy barks')
      assert_equal ['dog', 1.0], lsi.classify_with_confidence('My puppy barks')
    end

    # "Add documents": add converts keyword categories to Strings while
    # add_item stores the category as passed, so classify returns "dog" vs :dog.
    def test_lsi_add_documents_category_types
      lsi = Classifier::LSI.new
      lsi.add(dog: 'dog puppy canine bark fetch')

      assert_equal 'dog', lsi.classify('My puppy barks')

      symbol_lsi = Classifier::LSI.new
      symbol_lsi.add_item('dog puppy canine bark fetch', :dog)

      assert_equal :dog, symbol_lsi.classify('My puppy barks')
    end

    def test_lsi_voting_settings
      assert_equal 10, Classifier::LSI.new(vote_neighbors: 10).vote_neighbors
      assert_equal :sum, Classifier::LSI.new(vote: :sum).vote_rule
      assert_equal :nearest, Classifier::LSI.new.vote_rule
    end

    def test_lsi_classify_with_no_matching_terms
      lsi = Classifier::LSI.new
      lsi.add(dog: 'dog puppy canine bark fetch', cat: 'cat kitten feline meow purr')

      assert_equal 'dog', lsi.classify('quantum chromodynamics')
      assert_equal [nil, nil], lsi.classify_with_confidence('quantum chromodynamics')
      assert_equal({ 'dog' => 0.0 }, lsi.vote('quantum chromodynamics'))
    end

    def test_lsi_search_returns_documents_ranked_by_similarity
      lsi = Classifier::LSI.new
      lsi.add(dog: 'dog puppy canine bark fetch', cat: 'cat kitten feline meow purr')

      assert_equal ['dog puppy canine bark fetch', 'cat kitten feline meow purr'], lsi.search('puppy', 2)
      assert_equal ['cat kitten feline meow purr'], lsi.find_related('dog puppy canine bark fetch', 1)
      assert_equal 2, lsi.items.size
    end

    def test_lsi_manual_index_build
      lsi = Classifier::LSI.new(auto_rebuild: false)
      lsi.add(dog: 'dog puppy canine bark fetch')
      lsi.add(cat: 'cat kitten feline meow purr')
      lsi.build_index

      refute_predicate lsi, :needs_rebuild?
    end

    def test_lsi_incremental_mode_needs_manual_index_control
      lsi = Classifier::LSI.new(incremental: true, auto_rebuild: false, max_rank: 100)
      lsi.add(tech: incremental_corpus)
      lsi.build_index

      assert_predicate lsi, :incremental_enabled?

      lsi.add(tech: 'Go is a fast compiled language for backend systems')

      assert_predicate lsi, :incremental_enabled?
      assert_equal 5, lsi.current_rank
    end

    def test_lsi_incremental_mode_never_starts_under_auto_rebuild
      lsi = Classifier::LSI.new(incremental: true)
      lsi.add(tech: incremental_corpus)
      lsi.build_index

      refute_predicate lsi, :incremental_enabled?
    end

    def test_lsi_highest_ranked_stems_are_distinct
      lsi = animal_lsi

      assert_equal %i[dog puppi canin],
                   lsi.highest_ranked_stems('dog puppy canine bark fetch loyal', 3)
    end

    def test_lsi_highest_relative_content_returns_documents
      result = animal_lsi.highest_relative_content(2)

      assert_kind_of Array, result
      assert_equal 2, result.size
    end

    def test_lsi_shovel_adds_without_a_category
      lsi = animal_lsi

      assert_equal 3, lsi.items.size
    end

    def test_lsi_add_batch
      lsi = Classifier::LSI.new
      lsi.add_batch(tech: ['Ruby is elegant', 'Python is popular'],
                    sports: ['soccer goal', 'basketball hoop'])

      assert_equal 4, lsi.items.size
    end

    def test_bayes_append_category_is_an_alias
      classifier = Classifier::Bayes.new(:spam)
      classifier.append_category(:ham)

      assert_equal %w[Spam Ham], classifier.categories
    end

    def test_lsi_backend_is_native_or_ruby
      assert_includes %i[native ruby], Classifier::LSI.backend
    end

    def test_string_summary
      text = 'The dog barks loudly. The cat sleeps quietly. ' \
             'Birds sing sweetly in the morning light.'

      assert_equal 'The cat sleeps quietly.', text.summary(1)
    end

    # --- README.md and docs/knn.md -----------------------------------------

    def test_knn_quick_start
      knn = trained_knn

      assert_equal 'tech', knn.classify('programming code')
      assert_equal %w[tech sports], knn.categories
    end

    def test_knn_classify_with_neighbors
      result = trained_knn.classify_with_neighbors('programming code')

      assert_equal 'tech', result[:category]
      assert_equal 3, result[:neighbors].size
      assert_equal({ 'tech' => 2.0 }, result[:votes])
      assert_in_delta 1.0, result[:confidence]
    end

    def test_knn_train_is_an_alias_of_add
      knn = Classifier::KNN.new(k: 1)
      knn.train(tech: 'compiler')

      assert_equal ['tech'], knn.categories
    end

    def test_knn_exposes_and_updates_k
      knn = Classifier::KNN.new(k: 3)

      assert_equal 3, knn.k

      knn.k = 5

      assert_equal 5, knn.k
    end

    # --- README.md and docs/tfidf.md ---------------------------------------

    def test_tfidf_quick_start
      tfidf = Classifier::TFIDF.new
      tfidf.fit(['Ruby is great', 'Python is great', 'Ruby on Rails'])

      assert_equal({ rubi: 1.0 }, tfidf.transform('Ruby programming'))
      assert_predicate tfidf, :fitted?
    end

    def test_tfidf_raises_before_fit
      assert_raises(Classifier::NotFittedError) { Classifier::TFIDF.new.transform('Ruby') }
    end

    def test_tfidf_ngram_feature_names
      tfidf = Classifier::TFIDF.new(ngram_range: [1, 2])
      tfidf.fit(['machine learning rocks', 'machine learning is fun'])

      assert_equal %i[fun learn learn_fun learn_rock machin machin_learn],
                   tfidf.feature_names.sort.first(6)
    end

    def test_tfidf_exposes_document_frequency_bounds
      tfidf = Classifier::TFIDF.new(min_df: 2, max_df: 0.85)

      assert_equal 2, tfidf.min_df
      assert_in_delta 0.85, tfidf.max_df
    end

    def test_tfidf_fit_from_stream_counts_each_line_as_a_document
      tfidf = Classifier::TFIDF.new
      tfidf.fit_from_stream(Classifier::Streaming::MultiIO.new(corpus_paths))

      assert_equal 4, tfidf.num_documents
    end

    # --- docs/batch-classification.md --------------------------------------

    def test_batch_classification_example
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train(spam: 'Buy cheap pills now', ham: 'Meeting tomorrow at noon')

      assert_equal %w[Spam Ham], classifier.classify_batch(['Cheap pills', 'Lunch meeting'])
    end

    # --- docs/configuration.md ---------------------------------------------

    def test_word_hash_returns_stemmed_counts
      assert_equal({ rubi: 1, program: 1, eleg: 1 }, 'Ruby programming is elegant'.word_hash)
    end

    def test_stem_to_word_hash_maps_stems_to_whole_words
      mapping = 'Ruby programming is elegant and programming rocks'.stem_to_word_hash

      assert_equal({ rubi: 'ruby', program: 'programming', eleg: 'elegant', rock: 'rocks' }, mapping)
    end

    def test_default_min_word_length
      assert_equal 3, Classifier.config.min_word_length
    end

    def test_error_hierarchy
      assert_operator Classifier::NotFittedError, :<, Classifier::Error
      assert_operator Classifier::UnsavedChangesError, :<, Classifier::Error
      assert_operator Classifier::StorageError, :<, Classifier::Error
    end

    # --- docs/persistence.md -----------------------------------------------

    def test_save_and_load_a_file
      path = File.join(@tmpdir, 'model.json')
      trained_bayes.save_to_file(path)

      assert_equal 'Spam', Classifier::Bayes.load_from_file(path).classify('pills')
    end

    def test_file_storage_backend
      classifier = trained_bayes
      classifier.storage = Classifier::Storage::File.new(path: File.join(@tmpdir, 'model.json'))
      classifier.save

      loaded = Classifier::Bayes.load(storage: classifier.storage)

      assert_equal 'Spam', loaded.classify('pills')
    end

    def test_memory_storage_backend
      storage = Classifier::Storage::Memory.new
      classifier = Classifier::Bayes.new(:a, :b)
      classifier.train(a: 'alpha', b: 'beta')
      classifier.storage = storage
      classifier.save

      assert_equal %w[A B], Classifier::Bayes.load(storage: storage).categories
    end

    def test_storage_base_interface
      assert_equal %i[delete exists? read write],
                   Classifier::Storage::Base.instance_methods(false).sort
    end

    def test_readme_persistence_row_names_only_the_shipped_backends
      readme = File.read(File.expand_path('../../README.md', __dir__))
      row = readme[/^\| \*\*Persistence\*\* \|.*$/]

      refute_nil row, 'README Persistence row is missing'

      built_in, custom = row.split('custom backends', 2)
      shipped = (Classifier::Storage.constants - [:Base]).sort.map { |name| name.to_s.downcase }

      refute_nil custom, 'README Persistence row does not name custom backends'
      assert_includes built_in, "#{shipped.join(' and ')} built in"
      refute_match(/Redis|S3|SQL/, built_in)
      assert_includes custom, '`Storage::Base`'
      assert_includes row, '| ❌ Marshal only |'
    end

    def test_custom_storage_example
      doc = File.read(File.expand_path('../../docs/persistence.md', __dir__))

      refute_match(/write\(key, data\)/, doc)
      refute_match(/read\(key\)/, doc)
      refute_match(/exists\?\(key\)/, doc)
      refute_match(/delete\(key\)/, doc)
      assert_match(/`write\(data\)`/, doc)

      source = doc.scan(/```ruby\n(.*?)```/m).flatten.find do |body|
        body.match?(/class RedisStorage/)
      end

      refute_nil source, 'RedisStorage example is missing'

      sandbox = Module.new
      sandbox.module_eval(source, 'docs/persistence.md')
      storage = sandbox.const_get(:RedisStorage).new(
        redis: redis_double,
        key: 'classifier:spam_filter'
      )

      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train(spam: 'cheap pills', ham: 'meeting tomorrow')
      classifier.storage = storage
      classifier.save

      loaded = Classifier::Bayes.load(storage: storage)

      assert_equal 'Spam', loaded.classify('pills')
      assert_predicate storage, :exists?

      storage.delete

      refute_predicate storage, :exists?
      assert_nil storage.read
    end

    def test_rails_sections_state_the_storage_limits
      %w[README.md docs/persistence.md].each do |name|
        section = rails_section(name)&.gsub(/\s+/, ' ')

        refute_nil section, "#{name} has no Rails section"
        assert_includes section, 'bin/rails generate classifier:install'
        assert_includes section, 'tested on SQLite only'
        assert_includes section, 'whole model as JSON'
        assert_includes section, 'last write wins'
        assert_includes section, 'no locking'
        assert_includes section, 'call `reload`'
      end
    end

    def test_rails_reference_states_that_checkpoints_need_file_storage
      section = rails_section('docs/persistence.md').gsub(/\s+/, ' ')
      storage = keyed_storage_class.new(key: 'spam')
      classifier = Classifier::Bayes.new('Spam', 'Ham')
      classifier.storage = storage

      assert_raises(ArgumentError) { classifier.save_checkpoint('run-1') }
      assert_raises(ArgumentError) { Classifier::Bayes.load_checkpoint(storage: storage, checkpoint_id: 'run-1') }
      assert_includes section, '`save_checkpoint` and `load_checkpoint` work only with `Classifier::Storage::File`'
    end

    def test_rails_snippets_train_save_load_and_start_without_a_saved_model
      %w[README.md docs/persistence.md].each do |name|
        usage, first_run = rails_section(name).to_s.scan(/```ruby\n(.*?)```/m).flatten
        sandbox = Module.new
        sandbox.const_set(:ClassifierStorage, keyed_storage_class)

        refute_nil first_run, "#{name} has no first-run example"
        assert_equal ['Spam', 0], [sandbox.module_eval(first_run, name).categories.first, sandbox::ClassifierStorage.count]
        assert_equal 'Spam', sandbox.module_eval(usage, name)
        assert_equal 'Spam', sandbox.module_eval(first_run, name).classify('cheap pills')
      end
    end

    def test_reload_raises_when_dirty_and_reload_bang_discards
      storage = Classifier::Storage::Memory.new
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train(spam: 'cheap pills', ham: 'meeting tomorrow')
      classifier.storage = storage
      classifier.save
      classifier.add_category(:promo)
      classifier.train(promo: 'flash sale')

      assert_raises(Classifier::UnsavedChangesError) { classifier.reload }
      assert_includes classifier.categories, 'Promo'
      assert_predicate classifier, :dirty?

      classifier.reload!

      assert_equal %w[Spam Ham], classifier.categories
      refute_predicate classifier, :dirty?
    end

    def test_reload_and_reload_bang_raise_when_storage_is_empty
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.storage = Classifier::Storage::Memory.new

      assert_raises(Classifier::StorageError) { classifier.reload }
      assert_raises(Classifier::StorageError) { classifier.reload! }
    end

    def test_reload_docs_match_the_api
      persistence = File.read(File.expand_path('../../docs/persistence.md', __dir__))
      configuration = File.read(File.expand_path('../../docs/configuration.md', __dir__))

      assert_match(/`reload` reads the stored model again/, persistence)
      assert_match(/raises `Classifier::UnsavedChangesError`/, persistence)
      assert_match(/`reload!` discards unsaved changes/, persistence)
      assert_match(/Both raise\s+`Classifier::StorageError`/, persistence)
      refute_match(/`reload` discards unsaved changes/, persistence)

      assert_match(/`Classifier::UnsavedChangesError` \| `reload` would discard/, configuration)
      refute_match(/`reload!` would discard unsaved changes/, configuration)
    end

    def test_marshal_round_trip
      restored = Marshal.load(Marshal.dump(trained_bayes))

      assert_equal 'Spam', restored.classify('pills')
    end

    # --- docs/streaming.md -------------------------------------------------

    def test_train_from_stream_with_progress
      classifier = Classifier::Bayes.new(:spam, :ham)
      seen = []
      classifier.train_from_stream(:spam, File.open(corpus_paths.first)) do |progress|
        seen << progress.completed
      end

      assert_equal %w[Spam Ham], classifier.categories
      refute_empty seen
    end

    def test_multi_io_reads_paths_in_order
      lines = Classifier::Streaming::MultiIO.new(corpus_paths).each_line.to_a

      assert_equal ["cheap pills now\n", "buy viagra cheap\n",
                    "meeting tomorrow\n", "quarterly report\n"], lines
    end

    def test_multi_io_accepts_io_objects
      lines = []
      Classifier::Streaming::MultiIO.new([File.open(corpus_paths.first)]).each_line { |l| lines << l }

      assert_equal ["cheap pills now\n", "buy viagra cheap\n"], lines
    end

    def test_multi_io_returns_an_enumerator_without_a_block
      assert_instance_of Enumerator, Classifier::Streaming::MultiIO.new(corpus_paths).each_line
    end

    def test_train_batch_accepts_an_array
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train_batch(:spam, ['cheap pills', 'you won a prize'])

      assert_equal 'Spam', classifier.classify('pills')
    end

    # --- docs/tokenizers.md --------------------------------------------------

    def test_tokenizer_interface
      assert_equal %w[ruby rails ruby], PipeTokenizer.new.tokenize('Ruby|Rails|ruby')
      assert_raises(ArgumentError) { Classifier::Bayes.new(:a, :b, tokenizer: lambda(&:split)) }
    end

    def test_tokenizer_accepted_by_every_classifier
      tokenizer = Classifier::Tokenizer::NGram.new(range: [1, 2])

      [Classifier::Bayes.new(:spam, :ham, tokenizer: tokenizer),
       Classifier::LogisticRegression.new(:spam, :ham, tokenizer: tokenizer),
       Classifier::LSI.new(tokenizer: tokenizer),
       Classifier::KNN.new(k: 3, tokenizer: tokenizer),
       Classifier::TFIDF.new(tokenizer: tokenizer)].each do |model|
        assert_same tokenizer, model.tokenizer
      end
    end

    def test_tokenizer_ngram_example
      keep_stop_words = Classifier::Tokenizer::Default.new(stopwords: false)
      tokenizer = Classifier::Tokenizer::NGram.new(range: [1, 2], base: keep_stop_words)

      assert_equal %w[not good not_good], tokenizer.tokenize('Not good')

      classifier = not_good_bayes(tokenizer: tokenizer)

      assert_equal 'Negative', classifier.classify('not good')
      assert_equal 'Positive', classifier.classify('good')
      assert_equal 'Positive', not_good_bayes.classify('not good')
      assert_equal 'Positive', not_good_bayes(tokenizer: Classifier::Tokenizer::NGram.new(range: [1, 2])).classify('not good')
    end

    def test_tokenizer_ngram_keeps_new_york_together_without_stop_words
      keep = Classifier::Tokenizer::NGram.new(range: [1, 2], base: Classifier::Tokenizer::Default.new(stopwords: false))

      assert_equal %w[york time york_time], Classifier::Tokenizer::NGram.new(range: [1, 2]).tokenize('The New York Times')
      assert_equal %w[the new york time the_new new_york york_time], keep.tokenize('The New York Times')
    end

    def test_tokenizer_tfidf_rejects_ngram_range
      assert_raises(ArgumentError) do
        Classifier::TFIDF.new(ngram_range: [1, 2], tokenizer: Classifier::Tokenizer::NGram.new(range: [1, 2]))
      end
    end

    def test_tokenizer_japanese_example_with_tiny_segmenter
      begin
        require 'tiny_segmenter'
      rescue LoadError
        skip 'tiny_segmenter is not installed (it is optional and not a dependency)'
      end
      tokenizer_class = Class.new do
        include Classifier::Tokenizer

        def tokenize(text)
          TinySegmenter.new.segment(text).grep(/[[:alnum:]]/)
        end
      end

      assert_equal %w[野球 の 試合 で タイガース が 勝っ た], tokenizer_class.new.tokenize('野球の試合で、タイガースが勝った。')
      classifier = japanese_bayes(tokenizer_class.new)

      assert_equal 'Sports', classifier.classify('明日は野球の決勝戦')
      assert_equal 'Politics', classifier.classify('首相が国会で答弁した')
    end

    def test_tokenizer_character_pair_example
      tokenizer = CharacterPairTokenizer.new

      assert_equal %w[東京 京は は日 日本 本の の首 首都], tokenizer.tokenize('東京は日本の首都')

      classifier = japanese_bayes(tokenizer)

      assert_equal 'Sports', classifier.classify('明日は野球の決勝戦')
      assert_equal 'Politics', classifier.classify('首相が国会で答弁した')
      assert_equal 'Politics', Classifier::Bayes.from_json(classifier.to_json).classify('首相が国会で答弁した')
    end

    def test_tokenizer_default_pipeline_makes_a_japanese_sentence_one_term
      assert_equal({ 東京は日本の首都: 1 }, '東京は日本の首都'.word_hash)
    end

    def test_tokenizer_config_round_trip
      classifier = Classifier::Bayes.new(:a, :b, tokenizer: SplitTokenizer.new(separator: ','))
      classifier.train(a: 'x,y', b: 'z,w')
      json = JSON.parse(classifier.to_json)

      assert_equal({ 'class' => 'Docs::SplitTokenizer', 'config' => { 'separator' => ',' } }, json['tokenizer'])
      assert_equal ',', Classifier::Bayes.from_json(json).tokenizer.config['separator']
    end

    def test_tokenizer_save_errors
      anonymous = Class.new do
        include Classifier::Tokenizer

        def tokenize(text) = text.split
      end
      classifier = Classifier::Bayes.new(:a, :b, tokenizer: anonymous.new)
      classifier.train(a: 'x')

      assert_raises(Classifier::TokenizerError) { classifier.to_json }
      assert_predicate classifier, :dirty?

      json = Classifier::Bayes.new(:a, :b, tokenizer: PipeTokenizer.new).to_json.sub('Docs::PipeTokenizer', 'Docs::Missing')
      error = assert_raises(Classifier::TokenizerError) { Classifier::Bayes.from_json(json) }
      assert_match(/Docs::Missing/, error.message)

      json = json.sub('Docs::Missing', 'File')
      assert_raises(Classifier::TokenizerError) { Classifier::Bayes.from_json(json) }
    end

    # --- docs/evaluation.md --------------------------------------------------

    def test_evaluation_cross_validate_example
      result = evaluation_example_result
      spread = { mean: 0.8333333333333334, sd: 0.28867513459481287, values: [1.0, 1.0, 0.5] }

      assert_equal spread, result.accuracy
      assert_equal spread, result.macro_f1
      assert_equal({ ham: spread, spam: spread }, result.per_class_f1)
      assert_equal [42, 3], [result.seed, result.fold_count]
    end

    def test_evaluation_fold_scores
      fold = evaluation_example_result.folds.last

      assert_equal [2, 4, 0.5, 0.5], [fold.index, fold.validation_size, fold.accuracy, fold.macro_f1]
      assert_equal({ ham: 0.5, spam: 0.5 }, fold.per_class_f1)
    end

    def test_evaluation_colliding_labels_raise
      examples = [['spam', 'cheap pills'], ['Spam', 'free cash'], ['ham', 'lunch'], ['ham', 'notes']]

      assert_raises(ArgumentError) do
        Classifier::Evaluation.cross_validate(examples, folds: 2, seed: 42) { Classifier::Bayes.new }
      end
    end

    # --- skills/classifier/SKILL.md -----------------------------------------

    def test_skill_frontmatter_names_the_gem_and_lists_triggers
      frontmatter = skill_frontmatter
      description = frontmatter['description'].to_s

      assert_equal 'classifier', frontmatter['name']
      assert_match(/classif/i, description)
      assert_match(/spam/i, description)
      assert_match(/sentiment/i, description)
      assert_match(/routing/i, description)
      assert_match(/LSI/i, description)
      assert_match(/TF-IDF/i, description)
      assert_match(/Rails/i, description)
      assert_match(/classifier and keywords command/i, description)
    end

    def test_skill_choosing_section_tracks_the_gemspec_ruby_floor
      section = skill_section('Choosing the Right Gem', 2)
      gemspec = Gem::Specification.load(File.expand_path('../../classifier.gemspec', __dir__))
      operator, version = gemspec.required_ruby_version.requirements.first

      assert_includes section, "gem 'classifier'"
      assert_includes section, 'classifier-reborn'
      assert_includes section, "Ruby #{operator} #{version}"
    end

    def test_skill_bayes_quickstart
      section = skill_subsection('Bayes: spam, sentiment, routing')
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train(spam: 'Buy viagra cheap pills now')
      classifier.train(spam: 'You won million dollars prize')
      classifier.train(ham: ['Meeting tomorrow at 3pm', 'Quarterly report attached'])

      assert_includes section, 'classifier.classify("Cheap pills!")  # => "Spam"'
      assert_equal 'Spam', classifier.classify('Cheap pills!')
    end

    def test_skill_logistic_regression_quickstart
      section = skill_subsection('Logistic Regression: calibrated probabilities')
      classifier = Classifier::LogisticRegression.new(:positive, :negative)
      classifier.train(positive: 'love amazing great wonderful')
      classifier.train(negative: 'hate terrible awful bad')
      classifier.fit
      probabilities = classifier.probabilities('I love it!')

      assert_includes section, 'classifier.classify("I love it!")  # => "Positive"'
      assert_includes section, 'classifier.probabilities("I love it!")'
      assert_equal 'Positive', classifier.classify('I love it!')
      assert_in_delta 1.0, probabilities.values.sum
      assert_operator probabilities['Positive'], :>, probabilities['Negative']
    end

    def test_skill_ruby_snippets_are_independently_copyable
      blocks = File.read(skill_path).scan(/^```ruby\n(.*?)^```/m).flatten

      refute_empty blocks
      blocks.each do |block|
        assert block.start_with?('require "classifier"'),
               "every Ruby snippet must start with require \"classifier\": #{block[0, 40]}"
      end
    end

    def test_skill_lsi_quickstart
      section = skill_subsection('LSI: semantic classification and search')
      lsi = Classifier::LSI.new
      lsi.add(dog: 'dog puppy canine bark fetch', cat: 'cat kitten feline meow purr')

      assert_includes section, 'lsi.classify("My puppy barks")  # => "dog"'
      assert_equal 'dog', lsi.classify('My puppy barks')
    end

    def test_skill_knn_quickstart
      section = skill_subsection('k-Nearest Neighbors: see which examples drove the answer')
      knn = Classifier::KNN.new(k: 3)
      %w[laptop coding software developer programming].each { |w| knn.add(tech: w) }
      %w[football basketball soccer goal team].each { |w| knn.add(sports: w) }
      result = knn.classify_with_neighbors('programming code')

      assert_includes section, 'result = knn.classify_with_neighbors("programming code")'
      assert_includes section, 'result[:votes]      # => {"tech" => 2.0}'
      assert_includes section, 'result[:confidence] # => 1.0'
      assert_equal 'tech', result[:category]
      assert_equal({ 'tech' => 2.0 }, result[:votes])
      assert_in_delta 1.0, result[:confidence]
      assert_equal 3, result[:neighbors].size
      assert_equal 'programming', result[:neighbors].first[:item]
    end

    def test_skill_tfidf_quickstart
      section = skill_subsection('TF-IDF: term weights for keyword extraction')
      tfidf = Classifier::TFIDF.new
      tfidf.fit(['Ruby is great', 'Python is great', 'Ruby on Rails'])

      assert_includes section, 'tfidf.transform("Ruby programming")  # => {rubi: 1.0}'
      assert_equal({ rubi: 1.0 }, tfidf.transform('Ruby programming'))
    end

    def test_skill_persistence_quickstart
      section = skill_subsection('Persistence: save and load a trained model')
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train(spam: 'cheap pills', ham: 'meeting tomorrow')
      classifier.storage = Classifier::Storage::File.new(path: File.join(@tmpdir, 'model.json'))
      classifier.save
      loaded = Classifier::Bayes.load(storage: classifier.storage)

      assert_includes section, 'loaded.classify("pills")  # => "Spam"'
      assert_equal 'Spam', loaded.classify('pills')
    end

    def test_skill_rails_section_names_the_generator_commands
      section = skill_section('Rails', 2)
      usage = File.read(File.expand_path('../../lib/generators/classifier/install/USAGE', __dir__))
      generator = File.expand_path('../../lib/generators/classifier/install/install_generator.rb', __dir__)

      assert_includes section, 'bin/rails generate classifier:install'
      assert_includes section, 'bin/rails db:migrate'
      assert_includes usage, 'bin/rails generate classifier:install'
      assert_path_exists generator, 'the Rails install generator is missing'
    end

    def test_skill_keywords_command
      section = skill_section('keywords Command', 2)
      model = File.join(@tmpdir, 'keywords.json')
      corpus = File.join(@tmpdir, 'corpus.txt')
      File.write(corpus, "Ruby is a programming language\n")

      fit = Classifier::Keywords::CLI.new(['-m', model, 'fit', corpus]).run
      score = Classifier::Keywords::CLI.new(['-m', model, 'Ruby is a programming language']).run
      info = Classifier::Keywords::CLI.new(['-m', model, 'info']).run

      assert_includes section, 'keywords fit corpus/*.txt'
      assert_includes section, '# => language:0.58 programming:0.58 ruby:0.58'
      assert_match(/\ASaved to /, fit[:output])
      assert_equal 0, fit[:exit_code]
      assert_equal 'language:0.58 programming:0.58 ruby:0.58', score[:output]
      assert_equal 'Documents: 1', info[:output].lines.first.chomp
    end

    private

    def evaluation_example_result
      examples = [
        [:spam, 'cheap pills for sale'], [:spam, 'win a cash prize now'],
        [:spam, 'cheap watches and pills'], [:spam, 'claim your free prize'],
        [:spam, 'free cash offer today'], [:spam, 'meeting about cheap pills'],
        [:ham, 'meeting notes from monday'], [:ham, 'project review at noon'],
        [:ham, 'lunch with the team today'], [:ham, 'budget report attached'],
        [:ham, 'notes from the project review'], [:ham, 'free for lunch on friday']
      ]
      Classifier::Evaluation.cross_validate(examples, folds: 3, seed: 42) do |train_rows|
        bayes = Classifier::Bayes.new(:spam, :ham)
        train_rows.each { |label, text| bayes.train(label, text) }
        bayes
      end
    end

    def not_good_bayes(tokenizer: nil)
      classifier = Classifier::Bayes.new(:positive, :negative, **(tokenizer ? { tokenizer: tokenizer } : {}))
      classifier.train(positive: ['A good movie', 'Really good acting', 'Good fun for everyone'])
      classifier.train(negative: ['Not good at all', 'The plot was not good', 'Boring and not fun'])
      classifier
    end

    def japanese_bayes(tokenizer)
      classifier = Classifier::Bayes.new(:sports, :politics, tokenizer: tokenizer)
      classifier.train(sports: %w[野球の試合でタイガースが勝った サッカーの決勝戦は明日です])
      classifier.train(politics: %w[首相が記者会見を開いた 国会で予算案が可決された])
      classifier
    end

    def redis_double
      Class.new do
        def initialize
          @store = {}
        end

        def set(key, data)
          @store[key] = data
        end

        def get(key)
          @store[key]
        end

        def exists?(key)
          @store.key?(key)
        end

        def del(key)
          @store.delete(key)
        end
      end.new
    end

    def trained_bayes
      classifier = Classifier::Bayes.new(:spam, :ham)
      classifier.train(spam: 'Buy viagra cheap pills now')
      classifier.train(spam: 'You won million dollars prize')
      classifier.train(ham: ['Meeting tomorrow at 3pm', 'Quarterly report attached'])
      classifier
    end

    def untrained_logistic_regression
      classifier = Classifier::LogisticRegression.new(:positive, :negative)
      classifier.train(positive: 'love amazing great wonderful')
      classifier.train(negative: 'hate terrible awful bad')
      classifier
    end

    def trained_knn
      knn = Classifier::KNN.new(k: 3)
      %w[laptop coding software developer programming].each { |w| knn.add(tech: w) }
      %w[football basketball soccer goal team].each { |w| knn.add(sports: w) }
      knn
    end

    def animal_lsi
      lsi = Classifier::LSI.new
      lsi.add(dog: 'dog puppy canine bark fetch loyal',
              cat: 'cat kitten feline meow purr independent')
      lsi << 'bird sparrow robin fly nest feather'
      lsi
    end

    def incremental_corpus
      [
        'Ruby is an elegant programming language for web development',
        'Python is a popular programming language for data science',
        'JavaScript runs in browsers and powers modern web applications',
        'Java is a compiled language used for enterprise backend systems',
        'Rust provides memory safety without a garbage collector runtime'
      ]
    end

    def rails_section(name)
      File.read(File.expand_path("../../#{name}", __dir__))[/^\#{2,} Rails\n(.*?)(?=^\#{2,} |\z)/m, 1]
    end

    def skill_frontmatter
      block = File.read(skill_path)[/\A---\n(.*?)\n---\n/m, 1]

      refute_nil block, 'skills/classifier/SKILL.md is missing YAML frontmatter'
      YAML.safe_load(block)
    end

    def skill_section(heading, level)
      hashes = '#' * level
      pattern = "^#{hashes} #{Regexp.escape(heading)}\\n(.*?)(?=^#{hashes}\\s|\\z)"
      section = File.read(skill_path)[Regexp.new(pattern, Regexp::MULTILINE), 1]

      refute_nil section, "the skill is missing the '#{hashes} #{heading}' section"
      section
    end

    def skill_subsection(heading)
      pattern = "^### #{Regexp.escape(heading)}\\n(.*?)(?=^###\\s|^##\\s|\\z)"
      section = File.read(skill_path)[Regexp.new(pattern, Regexp::MULTILINE), 1]

      refute_nil section, "the skill is missing the '### #{heading}' subsection"
      section
    end

    def skill_path
      File.expand_path('../../skills/classifier/SKILL.md', __dir__)
    end

    def keyed_storage_class
      rows = {}
      Class.new(Classifier::Storage::Base) do
        define_singleton_method(:count) { rows.size }
        define_method(:initialize) do |key:|
          super()
          @key = key
        end
        define_method(:write) { |data| rows[@key] = data }
        define_method(:read) { rows[@key] }
        define_method(:delete) { rows.delete(@key) }
        define_method(:exists?) { rows.key?(@key) }
      end
    end

    def corpus_paths
      @corpus_paths ||= begin
        a = File.join(@tmpdir, 'a.txt')
        b = File.join(@tmpdir, 'b.txt')
        File.write(a, "cheap pills now\nbuy viagra cheap\n")
        File.write(b, "meeting tomorrow\nquarterly report\n")
        [a, b]
      end
    end
  end
end
