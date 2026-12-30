require_relative '../test_helper'

class TFIDFTest < Minitest::Test
  def setup
    @doc1 = 'Dogs are great pets and very loyal'
    @doc2 = 'Cats are independent and self-sufficient'
    @doc3 = 'Birds can fly and sing beautiful songs'
    @doc4 = 'Dogs and cats are popular pets'
    @corpus = [@doc1, @doc2, @doc3, @doc4]
  end

  # Initialization tests

  def test_default_initialization
    tfidf = Classifier::TFIDF.new

    refute_predicate tfidf, :fitted?
    assert_empty tfidf.vocabulary
    assert_empty tfidf.idf
    assert_equal 0, tfidf.num_documents
  end

  def test_custom_min_df_integer
    tfidf = Classifier::TFIDF.new(min_df: 2)

    tfidf.fit(@corpus)

    # Terms appearing in only 1 document should be excluded
    tfidf.vocabulary.each_key do |term|
      doc_count = @corpus.count { |doc| doc.clean_word_hash.key?(term) }

      assert_operator doc_count, :>=, 2, "Term #{term} should appear in at least 2 documents"
    end
  end

  def test_custom_min_df_float
    tfidf = Classifier::TFIDF.new(min_df: 0.5)

    tfidf.fit(@corpus)

    # Terms appearing in less than 50% of documents should be excluded
    min_count = (@corpus.size * 0.5).ceil
    tfidf.vocabulary.each_key do |term|
      doc_count = @corpus.count { |doc| doc.clean_word_hash.key?(term) }

      assert_operator doc_count, :>=, min_count
    end
  end

  def test_custom_max_df_integer
    tfidf = Classifier::TFIDF.new(max_df: 2)

    tfidf.fit(@corpus)

    # Terms appearing in more than 2 documents should be excluded
    tfidf.vocabulary.each_key do |term|
      doc_count = @corpus.count { |doc| doc.clean_word_hash.key?(term) }

      assert_operator doc_count, :<=, 2
    end
  end

  def test_custom_max_df_float
    tfidf = Classifier::TFIDF.new(max_df: 0.5)

    tfidf.fit(@corpus)

    # Terms appearing in more than 50% of documents should be excluded
    max_count = (@corpus.size * 0.5).floor
    tfidf.vocabulary.each_key do |term|
      doc_count = @corpus.count { |doc| doc.clean_word_hash.key?(term) }

      assert_operator doc_count, :<=, max_count
    end
  end

  def test_invalid_min_df_raises
    assert_raises(ArgumentError) { Classifier::TFIDF.new(min_df: -1) }
    assert_raises(ArgumentError) { Classifier::TFIDF.new(min_df: 1.5) }
    assert_raises(ArgumentError) { Classifier::TFIDF.new(min_df: 'invalid') }
  end

  def test_invalid_max_df_raises
    assert_raises(ArgumentError) { Classifier::TFIDF.new(max_df: -1) }
    assert_raises(ArgumentError) { Classifier::TFIDF.new(max_df: 1.5) }
    assert_raises(ArgumentError) { Classifier::TFIDF.new(max_df: 'invalid') }
  end

  def test_invalid_ngram_range_raises
    assert_raises(ArgumentError) { Classifier::TFIDF.new(ngram_range: [2, 1]) }
    assert_raises(ArgumentError) { Classifier::TFIDF.new(ngram_range: [0, 1]) }
    assert_raises(ArgumentError) { Classifier::TFIDF.new(ngram_range: [1]) }
    assert_raises(ArgumentError) { Classifier::TFIDF.new(ngram_range: 'invalid') }
  end

  def test_custom_min_word_length
    tfidf = Classifier::TFIDF.new(min_word_length: 5)
    tfidf.fit(@corpus)

    v = tfidf.transform('Dogs are loyal')

    assert_equal(1, v.count)
    assert_in_delta(1.0, v[:loyal])
  end

  # Fit tests

  def test_fit_builds_vocabulary
    tfidf = Classifier::TFIDF.new

    tfidf.fit(@corpus)

    assert_predicate tfidf, :fitted?
    refute_empty tfidf.vocabulary
    assert_equal @corpus.size, tfidf.num_documents
  end

  def test_fit_computes_idf
    tfidf = Classifier::TFIDF.new

    tfidf.fit(@corpus)

    refute_empty tfidf.idf
    assert_equal tfidf.vocabulary.size, tfidf.idf.size

    # All IDF values should be positive
    tfidf.idf.each_value do |idf_value|
      assert_operator idf_value, :>, 0
    end
  end

  def test_fit_idf_ordering
    # Terms appearing in fewer documents should have higher IDF
    docs = [
      'apple banana cherry',
      'apple banana date',
      'apple elderberry fig'
    ]
    tfidf = Classifier::TFIDF.new

    tfidf.fit(docs)

    # 'appl' appears in all 3 docs, 'banana' in 2, others in 1
    # IDF should be: rare terms > common terms
    assert_operator tfidf.idf[:elderberri], :>, tfidf.idf[:banana]
    assert_operator tfidf.idf[:banana], :>, tfidf.idf[:appl]
  end

  def test_fit_returns_self
    tfidf = Classifier::TFIDF.new

    result = tfidf.fit(@corpus)

    assert_same tfidf, result
  end

  def test_fit_with_empty_array_raises
    tfidf = Classifier::TFIDF.new

    assert_raises(ArgumentError) { tfidf.fit([]) }
  end

  def test_fit_with_non_array_raises
    tfidf = Classifier::TFIDF.new

    assert_raises(ArgumentError) { tfidf.fit('not an array') }
  end

  # Transform tests

  def test_transform_returns_tfidf_vector
    tfidf = Classifier::TFIDF.new
    tfidf.fit(@corpus)

    vector = tfidf.transform('Dogs are loyal pets')

    assert_instance_of Hash, vector
    refute_empty vector
    vector.each_value { |v| assert_kind_of Float, v }
  end

  def test_transform_before_fit_raises
    tfidf = Classifier::TFIDF.new

    assert_raises(Classifier::NotFittedError) { tfidf.transform('Some text') }
  end

  def test_transform_normalizes_vector
    tfidf = Classifier::TFIDF.new
    tfidf.fit(@corpus)

    vector = tfidf.transform('Dogs are loyal pets')

    # L2 norm should be 1 (or close to it due to floating point)
    magnitude = Math.sqrt(vector.values.sum { |v| v * v })

    assert_in_delta 1.0, magnitude, 0.0001
  end

  def test_transform_unknown_terms_ignored
    tfidf = Classifier::TFIDF.new
    tfidf.fit(['apple banana', 'cherry date'])

    # 'xyz' is not in vocabulary
    vector = tfidf.transform('apple xyz')

    refute vector.key?(:xyz)
    assert vector.key?(:appl)
  end

  def test_transform_empty_result_for_unknown_text
    tfidf = Classifier::TFIDF.new
    tfidf.fit(['apple banana', 'cherry date'])

    vector = tfidf.transform('xyz uvw')

    assert_empty vector
  end

  # fit_transform tests

  def test_fit_transform
    tfidf = Classifier::TFIDF.new

    vectors = tfidf.fit_transform(@corpus)

    assert_predicate tfidf, :fitted?
    assert_equal @corpus.size, vectors.size
    vectors.each { |v| assert_instance_of Hash, v }
  end

  # Sublinear TF tests

  def test_sublinear_tf
    # Create document with repeated term
    doc_with_repeats = 'dog dog dog dog cat'
    corpus = [doc_with_repeats, 'bird fish']

    tfidf_linear = Classifier::TFIDF.new(sublinear_tf: false)
    tfidf_sublinear = Classifier::TFIDF.new(sublinear_tf: true)

    tfidf_linear.fit(corpus)
    tfidf_sublinear.fit(corpus)

    vec_linear = tfidf_linear.transform(doc_with_repeats)
    vec_sublinear = tfidf_sublinear.transform(doc_with_repeats)

    # With sublinear TF, the ratio of dog to cat should be smaller
    # because 1 + log(4) < 4 (relative to 1 + log(1) = 1)
    ratio_linear = vec_linear[:dog] / vec_linear[:cat]
    ratio_sublinear = vec_sublinear[:dog] / vec_sublinear[:cat]

    assert_operator ratio_sublinear, :<, ratio_linear
  end

  # N-gram tests

  def test_bigrams
    tfidf = Classifier::TFIDF.new(ngram_range: [1, 2])

    tfidf.fit(['quick brown fox', 'lazy brown dog'])

    # Should have bigrams in vocabulary
    bigram_terms = tfidf.vocabulary.keys.select { |t| t.to_s.include?('_') }

    refute_empty bigram_terms, 'Should have bigram terms'
  end

  def test_bigrams_only
    tfidf = Classifier::TFIDF.new(ngram_range: [2, 2])

    tfidf.fit(['quick brown fox', 'lazy brown dog'])

    # Should only have bigrams (terms with underscore)
    tfidf.vocabulary.each_key do |term|
      assert_includes term.to_s, '_', "Term #{term} should be a bigram"
    end
  end

  def test_trigrams
    tfidf = Classifier::TFIDF.new(ngram_range: [1, 3])

    tfidf.fit(['quick brown fox jumps', 'lazy brown dog runs'])

    trigram_terms = tfidf.vocabulary.keys.select { |t| t.to_s.count('_') == 2 }

    refute_empty trigram_terms, 'Should have trigram terms'
  end

  def test_bigrams_respect_min_word_length
    long_words = Classifier::TFIDF.new(ngram_range: [2, 2], min_word_length: 6)
    long_words.fit(['quick brown jumped higher', 'lazy brown dogs sleeping'])

    assert_equal [:jump_higher], long_words.vocabulary.keys
    assert_equal [:jump_higher], long_words.transform('quick brown jumped higher').keys

    short_words = Classifier::TFIDF.new(ngram_range: [2, 2], min_word_length: 2)
    short_words.fit(['x ox farm', 'ox farm go'])

    assert_includes short_words.vocabulary.keys, :ox_farm
    refute_includes short_words.vocabulary.keys, :x_ox
  end

  # feature_names tests

  def test_feature_names
    tfidf = Classifier::TFIDF.new
    tfidf.fit(@corpus)

    names = tfidf.feature_names

    assert_instance_of Array, names
    assert_equal tfidf.vocabulary.size, names.size
    names.each { |n| assert_instance_of Symbol, n }
  end

  # Serialization tests

  def test_as_json
    tfidf = Classifier::TFIDF.new(min_df: 2, sublinear_tf: true)
    tfidf.fit(@corpus)

    data = tfidf.as_json

    assert_equal 1, data[:version]
    assert_equal 'tfidf', data[:type]
    assert_equal 2, data[:min_df]
    assert data[:sublinear_tf]
    assert data[:fitted]
    refute_empty data[:vocabulary]
    refute_empty data[:idf]
  end

  def test_to_json
    tfidf = Classifier::TFIDF.new
    tfidf.fit(@corpus)

    json = tfidf.to_json
    data = JSON.parse(json)

    assert_equal 'tfidf', data['type']
    assert data['fitted']
  end

  def test_from_json_string
    tfidf = Classifier::TFIDF.new(min_df: 2, sublinear_tf: true)
    tfidf.fit(@corpus)

    json = tfidf.to_json
    loaded = Classifier::TFIDF.from_json(json)

    assert_predicate loaded, :fitted?
    assert_equal tfidf.vocabulary.size, loaded.vocabulary.size
    assert_equal tfidf.num_documents, loaded.num_documents

    # Transform should produce same results
    original_vec = tfidf.transform('Dogs are great')
    loaded_vec = loaded.transform('Dogs are great')

    assert_equal original_vec, loaded_vec
  end

  def test_from_json_hash
    tfidf = Classifier::TFIDF.new
    tfidf.fit(@corpus)

    hash = JSON.parse(tfidf.to_json)
    loaded = Classifier::TFIDF.from_json(hash)

    assert_predicate loaded, :fitted?
    assert_equal tfidf.vocabulary.size, loaded.vocabulary.size
  end

  def test_from_json_invalid_type_raises
    invalid_json = { version: 1, type: 'invalid' }.to_json

    assert_raises(ArgumentError) { Classifier::TFIDF.from_json(invalid_json) }
  end

  # Marshal tests

  def test_marshal_dump_load
    tfidf = Classifier::TFIDF.new(min_df: 2, sublinear_tf: true)
    tfidf.fit(@corpus)

    dumped = Marshal.dump(tfidf)
    loaded = Marshal.load(dumped)

    assert_predicate loaded, :fitted?
    assert_equal tfidf.vocabulary, loaded.vocabulary
    assert_equal tfidf.idf, loaded.idf

    # Transform should produce same results
    original_vec = tfidf.transform('Dogs are great')
    loaded_vec = loaded.transform('Dogs are great')

    assert_equal original_vec, loaded_vec
  end

  def short_word_tfidf_corpus
    [
      'an ox is in the field',
      'the tv show was aired',
      'ox and tv appeared together in town'
    ]
  end

  def test_reload_restores_min_word_length
    query = 'ox on television and tv'
    tfidf = Classifier::TFIDF.new(min_word_length: 1)
    tfidf.fit(short_word_tfidf_corpus)
    original = tfidf.transform(query)

    refute_empty original
    assert_includes original, :ox

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'model.json')
      tfidf.save_to_file(path)

      other = Classifier::TFIDF.new
      other.storage = Classifier::Storage::File.new(path: path)
      other.reload!

      assert_equal 1, other.instance_variable_get(:@min_word_length)
      assert_equal original, other.transform(query)

      other_reload = Classifier::TFIDF.new
      other_reload.storage = Classifier::Storage::File.new(path: path)
      other_reload.reload

      assert_equal 1, other_reload.instance_variable_get(:@min_word_length)
      assert_equal original, other_reload.transform(query)
    end
  end

  def test_from_json_load_and_marshal_preserve_min_word_length
    query = 'ox on television and tv'
    tfidf = Classifier::TFIDF.new(min_word_length: 1)
    tfidf.fit(short_word_tfidf_corpus)
    original = tfidf.transform(query)

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'model.json')
      tfidf.save_to_file(path)

      assert_equal original, Classifier::TFIDF.from_json(File.read(path)).transform(query)
      assert_equal original, Classifier::TFIDF.load_from_file(path).transform(query)
      loaded = Classifier::TFIDF.load(storage: Classifier::Storage::File.new(path: path))

      assert_equal original, loaded.transform(query)
      marshaled = Marshal.load(Marshal.dump(tfidf))

      assert_equal 1, marshaled.instance_variable_get(:@min_word_length)
      assert_equal original, marshaled.transform(query)
    end
  end

  def test_fitted_vectorizer_can_be_made_shareable
    tfidf = Classifier::TFIDF.new.fit(@corpus)
    expected = tfidf.transform('Dogs are great')
    json = tfidf.to_json
    tfidf.send(:save_lock)

    Ractor.make_shareable(tfidf)

    assert Ractor.shareable?(tfidf)
    assert_equal expected, tfidf.transform('Dogs are great')
    assert_equal json, tfidf.to_json
  end

  def test_frozen_clones_can_be_made_shareable
    tfidf = Classifier::TFIDF.new.fit(@corpus)

    assert Ractor.shareable?(Ractor.make_shareable(tfidf.clone(freeze: true)))
    assert Ractor.shareable?(Ractor.make_shareable(tfidf.freeze.clone))
  end

  def test_unfrozen_clone_of_a_frozen_vectorizer_can_be_fitted
    copy = Classifier::TFIDF.new.fit(@corpus).freeze.clone(freeze: false)

    copy.fit(['birds sing high'])

    assert_includes copy.vocabulary.keys, :bird
  end

  def test_freeze_waits_for_the_lock
    tfidf = Classifier::TFIDF.new.fit(@corpus)
    freezer = nil

    tfidf.synchronize do
      freezer = Thread.new { tfidf.freeze }

      refute freezer.join(0.2), 'freeze ran while another thread held the lock'
    end

    assert_predicate freezer.value, :frozen?
  end

  def test_simultaneous_freezes_both_finish
    tfidf = Classifier::TFIDF.new.fit(@corpus)
    freezers = nil

    tfidf.synchronize do
      freezers = Array.new(2) { Thread.new { tfidf.freeze } }
      Thread.pass until freezers.all?(&:stop?)
    end

    assert_equal [tfidf, tfidf], freezers.map(&:value)
  end

  def test_copy_of_a_frozen_vectorizer_can_be_fitted
    copy = Classifier::TFIDF.new.fit(@corpus).freeze.dup

    copy.fit(['birds sing high'])

    assert_includes copy.vocabulary.keys, :bird
  end

  def test_marshal_load_without_min_word_length_uses_config_default
    tfidf = Classifier::TFIDF.new(min_word_length: 1)
    tfidf.fit(short_word_tfidf_corpus)
    data = tfidf.marshal_dump.first(8)

    original = Classifier.config.min_word_length
    Classifier.config.min_word_length = 1
    loaded = Classifier::TFIDF.allocate
    loaded.marshal_load(data)

    assert_equal 1, loaded.instance_variable_get(:@min_word_length)
    assert_equal tfidf.transform('ox on television and tv'), loaded.transform('ox on television and tv')
  ensure
    Classifier.config.min_word_length = original if original
  end

  def test_wrong_fit_arguments_do_not_end_another_fit
    started = Queue.new
    continue = Queue.new
    document = document_with_a_hook do
      started << true
      continue.pop
    end
    tfidf = saved_vectorizer
    fitter = Thread.new { tfidf.fit([document]) }

    assert started.pop(timeout: 5), 'the fit did not start'
    assert_raises(ArgumentError) { tfidf.fit([]) }
    assert_raises(ArgumentError) { tfidf.fit(nil) }
    assert_predicate tfidf, :dirty?
    assert_raises(Classifier::UnsavedChangesError) { tfidf.reload }
  ensure
    continue << true
    fitter&.join(5)
  end

  def test_wrong_fit_arguments_on_a_frozen_vectorizer_raise_argument_error
    tfidf = Classifier::TFIDF.new.fit(@corpus).freeze

    assert_raises(ArgumentError) { tfidf.fit([]) }
    assert_raises(ArgumentError) { tfidf.fit(nil) }
    assert_raises(FrozenError) { tfidf.fit(@corpus) }
  end

  def test_fit_that_raises_is_not_in_progress_afterwards
    tfidf = saved_vectorizer

    assert_raises(IOError) { tfidf.fit([document_with_a_hook { raise IOError }]) }
    refute_predicate tfidf, :dirty?
  end

  def test_fit_interrupted_after_it_is_counted_is_not_in_progress_afterwards
    tfidf = saved_vectorizer
    interrupted = false
    tfidf.define_singleton_method(:synchronize) do |&block|
      result = super(&block)
      next result if interrupted

      interrupted = true
      raise Interrupt
    end

    assert_raises(Interrupt) { tfidf.fit(@corpus) }
    refute_predicate tfidf, :dirty?
  end

  %i[dup clone].each do |copy_method|
    define_method("test_#{copy_method}_during_a_fit_has_no_fit_in_progress") do
      tfidf = saved_vectorizer
      copy = nil

      tfidf.fit([document_with_a_hook { copy = tfidf.public_send(copy_method) }])

      refute_predicate copy, :dirty?
      copy.fit(@corpus)
      copy.save

      refute_predicate copy, :dirty?
      assert_same copy, copy.reload
    end
  end

  def test_freeze_during_a_fit_keeps_the_error_of_the_fit
    tfidf = saved_vectorizer
    document = document_with_a_hook do
      tfidf.freeze
      raise IOError
    end

    assert_raises(IOError) { tfidf.fit([document]) }
    refute_predicate tfidf, :dirty?
  end

  def test_freeze_during_a_fit_refuses_the_new_vocabulary
    tfidf = saved_vectorizer
    expected = tfidf.to_json

    assert_raises(FrozenError) { tfidf.fit([document_with_a_hook { tfidf.freeze }]) }
    refute_predicate tfidf, :dirty?
    assert_equal expected, tfidf.to_json
  end

  def saved_vectorizer
    tfidf = Classifier::TFIDF.new
    tfidf.storage = Classifier::Storage::Memory.new
    tfidf.fit(@corpus)
    tfidf.save
    tfidf
  end

  def document_with_a_hook(&hook)
    document = +'dogs and cats'
    document.define_singleton_method(:clean_word_hash) do |*arguments|
      hook.call
      super(*arguments)
    end
    document
  end

  def test_reload_without_min_word_length_uses_config_default
    tfidf = Classifier::TFIDF.new(min_word_length: 1)
    tfidf.fit(short_word_tfidf_corpus)
    data = JSON.parse(tfidf.to_json)
    data.delete('min_word_length')

    original = Classifier.config.min_word_length
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'model.json')
      File.write(path, JSON.generate(data))
      begin
        Classifier.config.min_word_length = 4
        other = Classifier::TFIDF.new(min_word_length: 1)
        other.storage = Classifier::Storage::File.new(path: path)
        other.reload!

        assert_equal 4, other.instance_variable_get(:@min_word_length)
        assert_equal 4, Classifier::TFIDF.from_json(File.read(path)).instance_variable_get(:@min_word_length)
      ensure
        Classifier.config.min_word_length = original
      end
    end
  end

  # Edge cases

  def test_single_document_corpus
    tfidf = Classifier::TFIDF.new

    tfidf.fit(['Single document with words'])

    assert_predicate tfidf, :fitted?
    refute_empty tfidf.vocabulary
  end

  def test_document_with_only_stopwords
    tfidf = Classifier::TFIDF.new
    tfidf.fit(['the and or but', 'dog cat bird'])

    # Transform a document with only stopwords
    vector = tfidf.transform('the and or but')

    assert_empty vector
  end

  def test_repeated_fit_overwrites
    tfidf = Classifier::TFIDF.new

    tfidf.fit(['apple banana'])
    first_vocab = tfidf.vocabulary.dup

    tfidf.fit(['cherry date elderberry'])

    refute_equal first_vocab, tfidf.vocabulary
  end

  def test_unicode_text
    tfidf = Classifier::TFIDF.new

    tfidf.fit(['Caf manger boire', 'chteau jardin maison'])
    vector = tfidf.transform('Caf jardin')

    refute_empty vector
  end

  def test_very_long_document
    long_doc = (['word'] * 1000).join(' ')
    tfidf = Classifier::TFIDF.new

    tfidf.fit([long_doc, 'short document'])
    vector = tfidf.transform(long_doc)

    refute_empty vector
    # Should still be normalized
    magnitude = Math.sqrt(vector.values.sum { |v| v * v })
    assert_in_delta 1.0, magnitude, 0.0001 unless vector.empty?
  end

  def test_empty_document_in_corpus
    # Empty strings should not cause issues
    tfidf = Classifier::TFIDF.new

    tfidf.fit(['dog cat', '', 'bird fish'])

    assert_predicate tfidf, :fitted?
    assert_equal 3, tfidf.num_documents
  end

  def test_transform_empty_and_whitespace_documents
    tfidf = Classifier::TFIDF.new
    tfidf.fit(@corpus)

    # Inputs with no terms produce an empty vector instead of raising.
    documents = ['', '   ', "\t\n ", '!!! ???']
    documents.each do |document|
      vector = tfidf.transform(document)

      assert_empty vector, document.inspect
    end
  end

  def test_transform_mixed_known_and_unseen_terms
    tfidf = Classifier::TFIDF.new
    tfidf.fit(['apple banana', 'cherry date'])

    # The unseen term is dropped; the known term carries the whole,
    # normalized vector.
    vector = tfidf.transform('apple xyzzy')

    assert_equal [:appl], vector.keys
    assert_in_delta 1.0, vector[:appl]
  end

  def test_transform_frozen_empty_string
    tfidf = Classifier::TFIDF.new
    tfidf.fit(@corpus)

    assert_empty tfidf.transform(''.freeze)
  end

  def test_fit_documents_with_only_empty_content
    tfidf = Classifier::TFIDF.new

    # A corpus of empty, whitespace-only, and punctuation-only documents
    # still fits: it counts the documents but has no vocabulary.
    tfidf.fit(['', '   ', '!!!'])

    assert_predicate tfidf, :fitted?
    assert_empty tfidf.vocabulary
    assert_equal 3, tfidf.num_documents
    assert_empty tfidf.transform('dogs')
  end
end
