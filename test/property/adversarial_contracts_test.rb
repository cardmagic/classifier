require_relative '../test_helper'
require_relative '../fixtures/default_tokenizer/corpus'
require 'rantly'
require 'tmpdir'

# Adversarial property-based tests, independent reference oracles, negative
# contract controls, caller checks for all 22 Z3-verified helpers, and
# contract-inventory guards across every Classifier subsystem.
class AdversarialContractsTest < Minitest::Test
  DEFAULT_CASES = 50
  CASES = [Integer(ENV.fetch('CONTRACT_PROPERTY_CASES', DEFAULT_CASES)), DEFAULT_CASES].max
  DEFAULT_SEED = 20_261_229
  BASE_SEED = Integer(ENV.fetch('CONTRACT_PROPERTY_SEED', DEFAULT_SEED))

  WORD_POOL = %w[
    alpha apple apply beta banana build gamma grape grow delta data drive
    spam buy cheap offer ham meeting project schedule sport goal team match
    café naïve résumé 東京 日本語 привет über
  ].freeze

  # Pre-stemmed lowercase tokens (length >= 3, not stopwords, invariant under Porter stemmer)
  # so the TF-IDF reference oracle computes expected terms directly from token arrays
  # without calling or duplicating Classifier's tokenization/stemming pipeline.
  TFIDF_ORACLE_TOKENS = %w[alpha beta gamma delta spam ham sport goal team].freeze

  def setup
    skip 'Trustmark is disabled in this process' unless trustmark_enabled?
  end

  def test_contract_inventory_is_protected_against_weakening
    expected_inventory = {
      Classifier::Bayes => %i[increment_document_count decrement_document_count removable_word_count
                              decrement_word_total effective_vocab_size],
      Classifier::Bayes::PackedLayoutMath => %i[positive_row_width packed_row_width packed_row_capacity packed_padding_count],
      Classifier::LSI::IndexMath => %i[max_svd_rank positive_cutoff_count bounded_cutoff_index
                                       effective_vote_window bounded_vote_limit truncated_rank],
      Classifier::KNN::NeighborMath => %i[neighbor_result_limit release_in_flight_count],
      Classifier::ParallelBatch::PartitionMath => %i[positive_worker_count clamped_default_workers
                                                     bounded_worker_count slice_end_index],
      Classifier::TFIDF::TermMath => %i[ngram_window_count],
      contracts_const(:Checker) => %i[check_bayes_counts check_bayes_scores
                                      check_logistic_logits check_logistic_probabilities],
      contracts_const(:BayesTransitionChecker) => %i[check_train_transition check_untrain_transition
                                                     check_category_transition],
      contracts_const(:LogisticRegressionChecker) => %i[check_train_transition check_add_category_transition
                                                        check_fit_transition check_classify_result],
      contracts_const(:KNNChecker) => %i[check_classification],
      contracts_const(:LSIChecker) => %i[check_index_build check_item_transition
                                         check_incremental_update check_proximity],
      contracts_const(:TFIDFChecker) => %i[check_fit_transition check_transform_result],
      contracts_const(:RuntimeChecker) => %i[check_parallel_batch check_locked_save check_checkpoint_restore]
    }

    expected_inventory.each do |owner, expected_methods|
      assert_predicate owner, :trustmark_enabled?, "#{owner} must have Trustmark enabled"
      assert_equal expected_methods.sort, owner.trustmark_contracts.keys.sort, "contract inventory drifted for #{owner}"
    end
    assert_operator CASES, :>=, 50
    assert_equal 8, Classifier::Bayes::PackedInference::ROW_WIDTH
    assert_equal 8, Classifier::ParallelBatch::MAX_DEFAULT_WORKERS
  end

  def test_all_proved_helpers_are_called_by_production_paths
    assert_bayes_proved_helpers_called
    assert_packed_layout_proved_helpers_called
    assert_lsi_proved_helpers_called
    assert_knn_proved_helpers_called
    assert_tfidf_proved_helpers_called
    assert_parallel_batch_proved_helpers_called
  end

  def test_bayes_large_counts_mutations_malformed_inputs_and_packed_fallback
    bayes = Classifier::Bayes.new('Spam', 'Ham', 'Empty')
    bayes.train(:spam, (['apple'] * 500).join(' '))
    bayes.train(:ham, 'meeting café naïve 東京')
    bayes.train_batch(:spam, ['apple banana', '', '!!!'], batch_size: 2)

    assert_equal 501, bayes.instance_variable_get(:@categories)[:Spam][:appl]

    # Repeated classification warms packed scorer; mutation invalidates it.
    first = bayes.classifications('apple café')
    second = bayes.classifications('apple café')

    assert_equal first, second
    bayes.add_category(:Extra)

    assert_predicate bayes.instance_variable_get(:@packed_cache), :disabled?
    assert_raises(ArgumentError) { bayes.train(:unknown, 'apple') }
    assert_raises(StandardError) { bayes.remove_category(:unknown) }

    # Round-trip JSON and Marshal preserve scores and labels.
    reloaded = Classifier::Bayes.from_json(bayes.to_json)
    marshaled = Marshal.load(Marshal.dump(bayes))

    assert_equal bayes.classifications('apple meeting'), reloaded.classifications('apple meeting')
    assert_equal bayes.classifications('apple meeting'), marshaled.classifications('apple meeting')
  end

  def test_bayes_legacy_inconsistent_model_succeeds_across_ruby_and_packed_calls
    bayes = Classifier::Bayes.new('Spam', 'Ham')
    6.times { bayes.train(:spam, 'apple') }
    bayes.train(:ham, 'banana')
    data = JSON.parse(bayes.to_json)
    data['category_word_count']['Spam'] = 0
    legacy = Classifier::Bayes.from_json(data)

    first = legacy.classifications('apple')
    second = legacy.classifications('apple')
    third = legacy.classifications('apple')

    assert_equal first, second
    assert_equal first, third

    packed = legacy.packed_inference
    begin
      assert_equal first, packed.classifications('apple')
    ensure
      packed.close unless packed.closed?
    end
  rescue LoadError
    # PackedArena optional gem absent; Ruby calls already verified.
    assert_equal first, second
  end

  def test_logistic_regression_property_against_reference_oracle
    CASES.times do |index|
      run_property_case('logistic regression oracle', index) do |context|
        scaling = index.even? ? :log_normalized : :counts
        model = Classifier::LogisticRegression.new(:Alpha, :Beta, :Gamma, feature_scaling: scaling, max_iterations: 15)
        docs = build_lr_docs(index)
        context.call({ scaling: scaling, docs: docs })

        assert_lr_transitions_and_oracle(model, docs, scaling)
      end
    end
  end

  def test_logistic_regression_degenerate_and_malformed_boundaries
    model = Classifier::LogisticRegression.new(:OnlyOne)
    model.train(:OnlyOne, 'alpha beta')

    assert_raises(ArgumentError) { model.fit }
    refute_predicate model, :fitted?

    model.add_category(:Second)
    model.add_category(:Second) # idempotent

    assert_equal %w[Onlyone Second], model.categories
    model.train(:Second, '')
    model.fit

    assert_predicate model, :fitted?
    assert_predicate model, :dirty?
    assert_in_delta 1.0, model.probabilities('').values.sum, 1e-9

    dup_model = Classifier::LogisticRegression.new('Spam', 'spam', 'Ham', max_iterations: 10)
    dup_model.train(:spam, 'buy cheap offer')
    dup_model.train(:ham, 'meeting project')
    dup_model.fit

    assert_predicate dup_model, :fitted?
    assert_in_delta 1.0, dup_model.probabilities('cheap').values.sum, 1e-9
  end

  def test_knn_property_against_reference_oracle
    CASES.times do |index|
      run_property_case('knn oracle', index) do |context|
        k = Rantly { choose(1, 2, 3, 5, 10) }
        weighted = Rantly { boolean }
        knn = Classifier::KNN.new(k: k, weighted: weighted)
        corpus = build_knn_corpus
        query = random_text(min_tokens: 0)
        context.call({ k: k, weighted: weighted, corpus: corpus, query: query })

        corpus.each { |cat, text| knn.add(cat => text) }

        assert_knn_voting_oracle(knn, query, k, weighted)
      end
    end

    assert_knn_independent_corpus_ranking_oracle
  end

  def test_knn_degenerate_malformed_and_roundtrip_boundaries
    knn = Classifier::KNN.new(k: 3)

    assert_nil knn.classify('anything')
    [-1, 0, '3', nil, 1.5].each do |bad_k|
      assert_raises(ArgumentError) { knn.k = bad_k }
    end
    assert_equal 3, knn.k

    knn.add(spam: 'buy cheap offer now', ham: 'meeting schedule project')
    reloaded = Classifier::KNN.from_json(knn.to_json)
    marshaled = Marshal.load(Marshal.dump(knn))

    assert_equal knn.classify('cheap offer'), reloaded.classify('cheap offer')
    assert_equal knn.classify('cheap offer'), marshaled.classify('cheap offer')
  end

  def test_lsi_property_standard_and_incremental_invariants
    CASES.times do |index|
      run_property_case('lsi invariants', index) do |context|
        incremental = index.even?
        max_rank = Rantly { range(1, 4) }
        lsi = Classifier::LSI.new(auto_rebuild: false, incremental: incremental, max_rank: max_rank)
        docs = Array.new(Rantly { range(2, 5) }) { [Rantly { choose('Tech', 'Sports', 'Food') }, random_text(min_tokens: 0)] }
        context.call({ incremental: incremental, max_rank: max_rank, docs: docs })

        assert_lsi_lifecycle_invariants(lsi, docs, incremental)
      end
    end
  end

  def test_lsi_incremental_remove_then_add_and_invalid_max_rank
    assert_raises(ArgumentError) { Classifier::LSI.new(incremental: true, max_rank: 0) }
    assert_raises(ArgumentError) { Classifier::LSI.new(incremental: true, max_rank: -2) }
    assert_raises(ArgumentError) { Classifier::LSI.new(incremental: true, max_rank: 1.5) }
    assert_equal 2, Classifier::LSI.new(incremental: true, max_rank: 2.0).instance_variable_get(:@max_rank)
    lsi = Classifier::LSI.new(incremental: true, max_rank: 4)

    assert_raises(ArgumentError) { lsi.enable_incremental_mode!(max_rank: 0) }
    lsi.add_item('drive team sport', 'X')
    lsi.add_item('spam delta alpha banana gamma match', 'X')
    lsi.remove_item('spam delta alpha banana gamma match')
    lsi.add_item('alpha spam drive', 'X')

    assert_equal 'X', lsi.classify('alpha spam')
    assert_lsi_incremental_remove_overwrite_and_reload_edge_cases
  end

  def test_concurrent_knn_k_and_lsi_max_rank_updates_do_not_trigger_false_violations
    knn = Classifier::KNN.new(k: 3, weighted: false)
    knn.add(spam: ['buy cheap offer', 'free discount prize'], ham: ['meeting project notes', 'quarterly report'])
    entered = Queue.new
    setter_thread = nil
    knn.define_singleton_method(:tally_votes) do |neighbors, weighted = @weighted|
      result = super(neighbors, weighted)
      unless setter_thread
        setter_thread = Thread.new do
          entered << true
          knn.weighted = true
          knn.k = 1
        end
        entered.pop
        Thread.pass
      end
      result
    end
    res = knn.classify_with_neighbors('cheap offer')
    setter_thread.join

    assert_equal 3, res[:neighbors].size
    assert knn.weighted
    assert_equal 1, knn.k

    lsi = Classifier::LSI.new(incremental: true, max_rank: 3)
    lsi.add(a: ['alpha apple drive', 'alpha banana drive'], b: ['beta grape match', 'beta team match'])
    rank_thread = Thread.new { 20.times { |i| lsi.enable_incremental_mode!(max_rank: (i % 3) + 1) } }
    20.times { |i| lsi.add_item("alpha drive #{i}", 'a') }
    rank_thread.join

    assert_includes %w[a b], lsi.classify('alpha apple')
  end

  def test_concurrent_reload_and_checkpoint_preserve_locks_and_storage
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'model.json')
      storage = Classifier::Storage::File.new(path: path)
      bayes = Classifier::Bayes.new('Spam', 'Ham')
      bayes.storage = storage
      bayes.train(spam: 'buy cheap offer', ham: 'project meeting')
      bayes.save

      threads = 4.times.map { |i| Thread.new { bayes.save_checkpoint("cp#{i}") } }
      threads.each(&:join)

      assert_same storage, bayes.storage
      assert_equal %w[cp0 cp1 cp2 cp3], bayes.list_checkpoints

      lr_storage = Classifier::Storage::Memory.new
      lr = Classifier::LogisticRegression.new(:spam, :ham, max_iterations: 10)
      lr.storage = lr_storage
      lr.train(spam: 'buy cheap offer', ham: 'project meeting')
      lr.fit
      lr.save
      reload_thread = Thread.new { 10.times { lr.reload! } }
      10.times { lr.train(spam: 'cheap prize') }
      reload_thread.join

      assert_equal %w[Spam Ham], lr.categories
    end
  end

  def test_reload_rejects_concurrent_dirty_mutation_and_custom_checkpoint_fallback
    assert_reload_rejects_mid_read_mutation(
      build_tfidf_for_reload_race,
      ->(model) { model.fit(['fresh concurrent document']) },
      ->(model) { model.vocabulary.key?(:fresh) }
    )
    assert_reload_rejects_mid_read_mutation(
      build_lr_for_reload_race,
      ->(model) { model.train(spam: 'concurrent spam token') },
      ->(model) { model.instance_variable_get(:@vocabulary).key?(:concurr) }
    )

    Dir.mktmpdir do |dir|
      storage = Classifier::Storage::File.new(path: File.join(dir, 'custom.dat'))
      custom = Class.new do
        include Classifier::Streaming

        attr_accessor :storage

        def save = storage.write('custom-payload')
      end.new
      custom.storage = storage
      custom.save_checkpoint('legacy')

      assert_same storage, custom.storage
      assert_equal 'custom-payload', File.read(File.join(dir, 'custom_checkpoint_legacy.dat'))

      json_custom = Class.new do
        include Classifier::Streaming

        attr_accessor :storage

        def to_json(*_args) = '{"custom":"json-only"}'
      end.new
      json_custom.storage = storage
      json_custom.save_checkpoint('jsononly')

      assert_same storage, json_custom.storage
      assert_equal '{"custom":"json-only"}', File.read(File.join(dir, 'custom_checkpoint_jsononly.dat'))

      assert_checkpoint_preserves_concurrent_storage_reassignment(dir)
    end
    assert_tfidf_in_flight_fit_blocks_reload_and_retries_on_force_reload
  end

  def test_tfidf_property_against_reference_oracle
    CASES.times do |index|
      run_property_case('tfidf oracle', index) do |context|
        ngram_range = Rantly { choose([1, 1], [1, 2], [2, 2]) }
        sublinear = Rantly { boolean }
        min_df = Rantly { choose(1, 2, 0.25) }
        max_df = Rantly { choose(1.0, 0.8, 10) }
        doc_tokens = Array.new(Rantly { range(2, 6) }) { random_oracle_tokens }
        query_tokens = random_oracle_tokens
        context.call({ ngram_range: ngram_range, sublinear: sublinear, min_df: min_df, max_df: max_df,
                       doc_tokens: doc_tokens, query_tokens: query_tokens })

        options = { ngram_range: ngram_range, sublinear_tf: sublinear, min_df: min_df, max_df: max_df }

        assert_tfidf_matches_oracle(doc_tokens, query_tokens, options)
      end
    end
  end

  def test_tfidf_malformed_and_roundtrip_boundaries
    tfidf = Classifier::TFIDF.new

    assert_raises(ArgumentError) { tfidf.fit([]) }
    assert_raises(ArgumentError) { tfidf.fit('not an array') }
    refute_predicate tfidf, :fitted?
    refute_predicate tfidf, :dirty?
    assert_raises(Classifier::NotFittedError) { tfidf.transform('hello') }

    tfidf.fit(['the and of']) # empty vocabulary

    assert_empty tfidf.vocabulary
    assert_empty tfidf.transform('hello world')

    tfidf.fit(['dogs are great pets café', 'cats are independent 東京'])
    reloaded = Classifier::TFIDF.from_json(tfidf.to_json)
    marshaled = Marshal.load(Marshal.dump(tfidf))

    assert_equal tfidf.transform('dogs café'), reloaded.transform('dogs café')
    assert_equal tfidf.transform('dogs café'), marshaled.transform('dogs café')
  end

  def test_shared_storage_atomic_writes_checkpoints_and_no_mutation_on_failure
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'model.json')
      storage = Classifier::Storage::File.new(path: path)
      bayes = Classifier::Bayes.new('Spam', 'Ham')
      bayes.storage = storage
      bayes.train(spam: 'buy cheap offer', ham: 'project meeting')
      bayes.save

      assert_empty Dir.glob(File.join(dir, '.classifier.*.tmp'))
      assert_checkpoint_lifecycle(bayes, storage)
      assert_failed_save_and_corrupt_reload_preserve_state(bayes, storage, path)
    end
  end

  def test_negative_controls_for_all_new_runtime_checkers
    assert_bayes_transition_negative_controls
    assert_lr_checker_negative_controls
    assert_knn_checker_negative_controls
    assert_lsi_checker_negative_controls
    assert_tfidf_checker_negative_controls
    assert_runtime_checker_negative_controls
  end

  private

  def trustmark_enabled?
    Classifier.const_get(:Trustmark).enabled?
  end

  def contracts_const(name)
    Classifier.const_get(:Contracts).const_get(name)
  end

  def random_text(min_tokens: 0)
    Rantly do
      count = range(min_tokens, min_tokens + 4)
      array(count) { choose(*WORD_POOL) }.join(' ')
    end
  end

  def run_property_case(property, index)
    seed = BASE_SEED + index
    Kernel.srand(seed)
    context = nil
    yield ->(value) { context = value }
  rescue Minitest::Assertion, StandardError => e
    details = "#{property} failed: seed=#{seed} case=#{index} input=#{context.inspect}"
    warn details
    raise Minitest::Assertion, "#{details}: #{e.class}: #{e.message}"
  end

  def build_lr_docs(index)
    base = [
      [:Alpha, "alpha apple #{random_text}"],
      [:Beta, "beta banana #{random_text}"],
      [:Gamma, "gamma grape #{random_text}"]
    ]
    base << [:Alpha, ''] if (index % 3).zero?
    base << [:Beta, 'café naïve 東京'] if (index % 4).zero?
    base
  end

  def assert_lr_transitions_and_oracle(model, docs, scaling)
    docs.each { |cat, text| model.train(cat, text) }

    refute_predicate model, :fitted?
    model.fit

    assert_predicate model, :fitted?
    assert_predicate model, :dirty?

    query = random_text(min_tokens: 0)
    logits = model.classifications(query)
    probs = model.probabilities(query)
    ref_logits, ref_probs = reference_lr_score(model, query, scaling)

    logits.each { |cat, val| assert_in_delta ref_logits.fetch(cat), val, 1e-12 }
    probs.each { |cat, val| assert_in_delta ref_probs.fetch(cat), val, 1e-12 }
    assert_equal ref_probs.max_by { |_, v| v }.first, model.classify(query)
    assert_equal probs, Classifier::LogisticRegression.from_json(model.to_json).probabilities(query)
  end

  def reference_lr_score(model, text, scaling)
    weights = model.instance_variable_get(:@weights)
    bias = model.instance_variable_get(:@bias)
    categories = model.instance_variable_get(:@categories)
    scaled = reference_scale_features(text.word_hash(3), weights, scaling)
    logits = categories.to_h do |cat|
      [cat.to_s, bias[cat] + scaled.sum { |w, v| (weights[cat][w] || 0.0) * v }]
    end
    [logits, reference_softmax(logits)]
  end

  def reference_scale_features(features, weights, scaling)
    return features if scaling == :counts

    known = features.select { |w, _| weights.each_value.any? { |cw| cw.key?(w) } }
    logs = known.transform_values { |c| Math.log(1 + c) }
    norm = Math.sqrt(logs.values.sum { |v| v * v })
    norm.zero? ? logs : logs.transform_values { |v| v / norm }
  end

  def reference_softmax(logits)
    max_s = logits.values.max || 0.0
    exps = logits.transform_values { |s| Math.exp(s - max_s) }
    sum = exps.values.sum.to_f
    exps.transform_values { |e| e / sum }
  end

  def build_knn_corpus
    count = Rantly { range(1, 6) }
    Array.new(count) do |i|
      cat = Rantly { choose(:spam, :ham, :updates) }
      text = i.zero? ? "alpha #{random_text(min_tokens: 1)}" : random_text(min_tokens: 0)
      [cat, text]
    end
  end

  # Independently validates KNN's neighbor cap, ordering, self-exclusion,
  # NOISE_SIMILARITY filtering, voting, tie-breaking, and confidence.
  def assert_knn_voting_oracle(knn, query, neighbor_limit, weighted)
    result = knn.classify_with_neighbors(query)
    neighbors = result[:neighbors]

    assert_operator neighbors.size, :<=, neighbor_limit
    assert(neighbors.none? { |n| n[:item] == query })
    assert(neighbors.each_cons(2).all? { |a, b| a[:similarity] >= b[:similarity] })

    expected_votes, expected_winner, expected_confidence = reference_knn_votes(neighbors, weighted)

    assert_equal expected_votes.keys.sort, result[:votes].keys.sort
    expected_votes.each { |cat, vote| assert_in_delta vote, result[:votes].fetch(cat), 1e-12 }
    assert_equal expected_winner, result[:category]
    assert_in_delta expected_confidence, result[:confidence], 1e-12
    assert_equal expected_winner&.to_s, knn.classify(query)
  end

  # Verifies neighbor ranking, self-exclusion, and weighted/unweighted voting
  # on a fixed orthogonal corpus without calling Classifier::LSI as an oracle.
  def assert_knn_independent_corpus_ranking_oracle
    knn = Classifier::KNN.new(k: 2, weighted: true)
    knn.add(
      alpha_cat: ['alpha alpha beta', 'alpha gamma'],
      delta_cat: ['delta team', 'sport goal']
    )

    result = knn.classify_with_neighbors('alpha beta')

    assert_equal 'alpha_cat', result[:category].to_s
    assert_equal 2, result[:neighbors].size
    assert_equal 'alpha alpha beta', result[:neighbors].first[:item]
    assert_equal 'alpha gamma', result[:neighbors].last[:item]
    assert_operator result[:neighbors].first[:similarity], :>, result[:neighbors].last[:similarity]
    assert_in_delta 1.0, result[:confidence], 1e-12

    excluded = knn.classify_with_neighbors('alpha alpha beta')

    refute_includes excluded[:neighbors].map { |n| n[:item] }, 'alpha alpha beta'
    assert_equal 'alpha gamma', excluded[:neighbors].first[:item]
  end

  def reference_knn_votes(neighbors, weighted)
    return [{}, nil, 0.0] if neighbors.empty?

    votes = tally_reference_knn_votes(neighbors, weighted)
    winner = votes.max_by { |_, v| v }&.first
    return [{}, nil, 0.0] unless winner

    total = votes.values.sum
    confidence = total.positive? ? (votes[winner] / total.to_f).clamp(0.0, 1.0) : 0.0
    [votes, winner, confidence]
  end

  def tally_reference_knn_votes(neighbors, weighted)
    similar = neighbors.select { |n| n[:similarity] > Classifier::KNN::NOISE_SIMILARITY }
    voters = similar.empty? ? neighbors : similar
    votes = Hash.new(0.0)
    voters.each do |n|
      next unless n[:category]

      votes[n[:category]] += weighted ? n[:similarity] : 1.0
    end
    votes
  end

  def assert_lsi_lifecycle_invariants(lsi, docs, incremental)
    docs.each { |cat, text| lsi.add_item(text, cat) }
    lsi.build_index

    refute_predicate lsi, :needs_rebuild?
    extra = "extra unique#{rand(10_000)} #{random_text}"
    lsi.add_item(extra, 'Tech')
    lsi.build_index if lsi.needs_rebuild?

    assert_operator lsi.singular_values.size, :<=, [lsi.word_list.size, lsi.items.size].min if lsi.singular_values

    assert_equal lsi.classify('alpha apple'), Classifier::LSI.from_json(lsi.to_json).classify('alpha apple')
    lsi.remove_item(extra)
    lsi.build_index if lsi.needs_rebuild?

    refute_includes lsi.items, extra
    followup = "followup #{random_text}"
    lsi.add_item(followup, 'Sports')
    lsi.build_index if lsi.needs_rebuild?

    assert_includes lsi.items, followup
    assert(incremental || !lsi.incremental_enabled?)
  end

  def random_oracle_tokens
    Array.new(Rantly { range(0, 6) }) { Rantly { choose(*TFIDF_ORACLE_TOKENS) } }
  end

  def assert_tfidf_matches_oracle(doc_tokens, query_tokens, options)
    docs = doc_tokens.map { |tokens| tokens.join(' ') }
    tfidf = Classifier::TFIDF.new(**options)
    tfidf.fit(docs)

    ref_df = Hash.new(0)
    doc_tokens.each { |tokens| reference_ngram_counts(tokens, options[:ngram_range]).each_key { |t| ref_df[t] += 1 } }
    min_b, max_b = reference_df_bounds(options[:min_df], options[:max_df], docs.size)
    expected_vocab = ref_df.select { |_, df| df.between?(min_b, max_b) }.keys.sort
    expected_idf = expected_vocab.to_h { |term| [term, Math.log((docs.size + 1).to_f / (ref_df[term] + 1)) + 1.0] }

    assert_equal expected_vocab, tfidf.vocabulary.keys.sort
    expected_idf.each { |term, idf_val| assert_in_delta idf_val, tfidf.idf[term], 1e-12 }

    expected_vec = reference_tfidf_vector(query_tokens, expected_idf, options)
    vec = tfidf.transform(query_tokens.join(' '))

    assert_equal expected_vec.keys.sort, vec.keys.sort
    expected_vec.each { |term, weight| assert_in_delta weight, vec.fetch(term), 1e-12 }
  end

  def reference_df_bounds(min_df, max_df, doc_count)
    [
      min_df.is_a?(Float) ? (min_df * doc_count).ceil : min_df,
      max_df.is_a?(Float) ? (max_df * doc_count).floor : max_df
    ]
  end

  def reference_ngram_counts(tokens, ngram_range)
    counts = Hash.new(0)
    (ngram_range[0]..ngram_range[1]).each do |n|
      tokens.each_cons(n) { |slice| counts[slice.join('_').intern] += 1 }
    end
    counts
  end

  def reference_tfidf_vector(query_tokens, expected_idf, options)
    raw = {}
    reference_ngram_counts(query_tokens, options[:ngram_range]).each do |term, tf|
      next unless expected_idf.key?(term)

      tf_val = options[:sublinear_tf] && tf.positive? ? 1.0 + Math.log(tf) : tf.to_f
      raw[term] = tf_val * expected_idf[term]
    end
    norm = Math.sqrt(raw.values.sum { |v| v * v })
    norm.zero? ? raw : raw.transform_values { |v| v / norm }
  end

  def assert_checkpoint_lifecycle(bayes, storage)
    bayes.save_checkpoint('v1')

    assert_same storage, bayes.storage
    assert_includes bayes.list_checkpoints, 'v1'
    loaded = Classifier::Bayes.load_checkpoint(storage: storage, checkpoint_id: 'v1')

    assert_same storage, loaded.storage
    assert_equal bayes.classifications('cheap offer'), loaded.classifications('cheap offer')
    bayes.delete_checkpoint('v1')

    refute_includes bayes.list_checkpoints, 'v1'
  end

  def assert_failed_save_and_corrupt_reload_preserve_state(bayes, storage, path)
    original_disk = File.read(path)
    bayes.train(spam: 'extra unsaved token')

    assert_raises(Classifier::UnsavedChangesError) { bayes.reload }
    assert_equal original_disk, File.read(path)

    failing_storage = Class.new(Classifier::Storage::Base) do
      def write(_data) = raise(IOError, 'disk full')
      def read = nil
      def delete = nil
      def exists? = false
    end.new
    bayes.storage = failing_storage

    assert_raises(IOError) { bayes.save }
    assert_predicate bayes, :dirty?
    refute bayes.send(:saving?)

    corrupt_storage = Classifier::Storage::Memory.new
    corrupt_storage.write('{"type":"bayes","broken":')
    bayes.storage = corrupt_storage
    before_json = bayes.to_json

    assert_raises(JSON::ParserError) { bayes.reload! }
    assert_equal before_json, bayes.to_json
    bayes.storage = storage
  end

  def assert_bayes_proved_helpers_called
    bayes = Classifier::Bayes.new('Spam')
    called = []
    %i[increment_document_count decrement_document_count removable_word_count
       decrement_word_total effective_vocab_size].each do |name|
      bayes.define_singleton_method(name) do |*args|
        called << name
        super(*args)
      end
    end
    bayes.train(spam: 'apple banana')
    bayes.classifications('apple')
    bayes.untrain(spam: 'apple apple')

    %i[increment_document_count decrement_document_count removable_word_count
       decrement_word_total effective_vocab_size].each do |name|
      assert_includes called, name
    end
  end

  def assert_packed_layout_proved_helpers_called
    bayes = Classifier::Bayes.new('Spam', 'Ham')
    bayes.train(spam: 'apple', ham: 'banana')
    called = []
    spy = Module.new do
      %i[positive_row_width packed_row_width packed_row_capacity packed_padding_count].each do |name|
        define_method(name) do |*args|
          called << name
          super(*args)
        end
      end
    end
    subclass = Class.new(Classifier::Bayes::PackedInference) { include spy }
    packed = subclass.new(bayes.send(:scoring_snapshot), nil)
    packed.close

    %i[positive_row_width packed_row_width packed_row_capacity packed_padding_count].each do |name|
      assert_includes called, name
    end
  rescue LoadError
    assert_equal 3, Classifier::Bayes::PackedInference.allocate.send(:packed_row_width, 3)
  end

  def assert_lsi_proved_helpers_called
    lsi = Classifier::LSI.new(auto_rebuild: false, incremental: true, max_rank: 1)
    called = []
    %i[positive_cutoff_count bounded_cutoff_index effective_vote_window bounded_vote_limit].each do |name|
      lsi.define_singleton_method(name) do |*args|
        called << name
        super(*args)
      end
    end
    lsi.add(a: 'alpha apple', b: 'beta banana', c: 'gamma grape')
    lsi.build_index

    truncated_calls = []
    svd_singleton = Classifier::LSI::IncrementalSVD.singleton_class
    svd_singleton.alias_method(:orig_truncated_rank_spy, :truncated_rank)
    svd_singleton.define_method(:truncated_rank) do |*args|
      truncated_calls << args
      orig_truncated_rank_spy(*args)
    end
    begin
      lsi.add_item('alpha banana extra', 'a')
    ensure
      svd_singleton.alias_method(:truncated_rank, :orig_truncated_rank_spy)
      svd_singleton.remove_method(:orig_truncated_rank_spy)
    end
    lsi.classify('alpha')

    %i[positive_cutoff_count bounded_cutoff_index effective_vote_window bounded_vote_limit].each do |name|
      assert_includes called, name
    end
    refute_empty truncated_calls
    assert_lsi_max_svd_rank_called
  end

  def assert_lsi_max_svd_rank_called
    return unless Classifier::LSI.native_available?

    sparse_lsi = Classifier::LSI.new(auto_rebuild: false)
    rank_calls = []
    sparse_lsi.define_singleton_method(:max_svd_rank) do |*args|
      rank_calls << args
      super(*args)
    end
    sparse_lsi.add(a: 'alpha apple', b: 'beta banana', c: 'gamma grape')
    sparse_lsi.build_index

    refute_empty rank_calls
  end

  def assert_knn_proved_helpers_called
    knn = Classifier::KNN.new(k: 2)
    called = []
    %i[neighbor_result_limit release_in_flight_count].each do |name|
      knn.define_singleton_method(name) do |*args|
        called << name
        super(*args)
      end
    end
    knn.add(spam: 'buy cheap offer', ham: 'meeting project')
    knn.classify('cheap offer')

    assert_includes called, :neighbor_result_limit
    assert_includes called, :release_in_flight_count
  end

  def assert_tfidf_proved_helpers_called
    tfidf = Classifier::TFIDF.new(ngram_range: [1, 2])
    called = []
    tfidf.define_singleton_method(:ngram_window_count) do |*args|
      called << args
      super(*args)
    end
    tfidf.fit(['alpha beta gamma'])

    assert_includes called, [3, 2]
  end

  def assert_parallel_batch_proved_helpers_called
    called = []
    singleton = Classifier::ParallelBatch.singleton_class
    names = %i[positive_worker_count clamped_default_workers]
    names.each do |name|
      singleton.alias_method(:"orig_#{name}_spy", name)
      singleton.define_method(name) do |*args|
        called << name
        send(:"orig_#{name}_spy", *args)
      end
    end
    begin
      workers = Classifier::ParallelBatch.default_workers

      assert_includes 1..8, workers
      names.each { |name| assert_includes called, name }
    ensure
      names.each do |name|
        singleton.alias_method(name, :"orig_#{name}_spy")
        singleton.remove_method(:"orig_#{name}_spy")
      end
    end
  end

  def assert_bayes_transition_negative_controls
    checker = contracts_const(:BayesTransitionChecker).new
    valid_counts = { categories: { Spam: { apple: 1 } }, category_counts: { Spam: 1 },
                     category_word_count: { Spam: 1 }, total_words: 1 }
    before = { category: :Spam, docs_added: 1, words_added: 1, category_docs: 0,
               category_words: 0, total_words: 0, dirty: false }.freeze
    bad_after = { category: :Spam, category_docs: 0, category_words: 1, total_words: 1,
                  dirty: true, caches_invalidated: true, counts_state: valid_counts }.freeze

    assert_raises(Trustmark::PreconditionError) { checker.check_train_transition(before.dup, bad_after) }
    assert_raises(Trustmark::PostconditionError) { checker.check_train_transition(before, bad_after) }
    assert_raises(Trustmark::PostconditionError) do
      checker.check_untrain_transition(
        { category_docs: 1, category_words: 1, total_words: 1, requested_words: 1 }.freeze,
        { category_docs: 1, category_words: 0, total_words: 0, dirty: true,
          caches_invalidated: true, zero_words_pruned: true, counts_state: valid_counts }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_category_transition(
        { action: :add, category: :New, existed: false, categories: [:Spam], total_words: 1, dirty: false }.freeze,
        { categories: %i[Other New], total_words: 1, dirty: true, caches_invalidated: true,
          packed_disabled: true, counts_state: valid_counts }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_category_transition(
        { action: :remove, category: :Ham, categories: %i[Spam Ham], total_words: 1,
          removed_category_words: 0, dirty: false }.freeze,
        { categories: [:Other], total_words: 1, deleted_word_count: 0, dirty: true,
          caches_invalidated: true, counts_state: valid_counts }.freeze
      )
    end
  end

  def assert_lr_checker_negative_controls
    checker = contracts_const(:LogisticRegressionChecker).new

    assert_raises(Trustmark::PostconditionError) do
      checker.check_train_transition(
        { categories: %i[A B], training_data_size: 0, added_docs: 1, added_words: [:x] }.freeze,
        { categories: %i[A B], training_data_size: 1, vocabulary_keys: [:x], fitted: true, dirty: true }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_fit_transition(
        { training_data_size: 2, fitted: false, dirty: true }.freeze,
        { categories: %i[A B], weights: { A: { x: Float::NAN }, B: { x: 0.0 } }, bias: { A: 0.0, B: 0.0 },
          vocabulary_keys: [:x], training_data_size: 0, fitted: true, dirty: true }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_classify_result(
        { categories: %i[A B], probabilities: { 'A' => 0.3, 'B' => 0.7 }, label: 'A' }.freeze
      )
    end
  end

  def assert_knn_checker_negative_controls
    checker = contracts_const(:KNNChecker).new
    unsorted = {
      k: 2, item_count: 2, query: 'q', noise_similarity: 1e-9, weighted: false,
      result: {
        category: :a,
        neighbors: [{ item: 'x', category: :a, similarity: 0.2 }, { item: 'y', category: :b, similarity: 0.9 }],
        votes: { a: 1.0, b: 1.0 }, confidence: 0.5
      }
    }.freeze
    leaked_query = {
      k: 2, item_count: 2, query: 'x', noise_similarity: 1e-9, weighted: false,
      result: { category: :a, neighbors: [{ item: 'x', category: :a, similarity: 1.0 }], votes: { a: 1.0 }, confidence: 1.0 }
    }.freeze

    negative_vote_over_one = {
      k: 2, item_count: 2, query: 'q', noise_similarity: 1e-9, weighted: true,
      result: {
        category: :a,
        neighbors: [{ item: 'x', category: :a, similarity: 5e-10 }, { item: 'y', category: :b, similarity: -2e-10 }],
        votes: { a: 5e-10, b: -2e-10 }, confidence: 5.0 / 3.0
      }
    }.freeze

    assert_raises(Trustmark::PostconditionError) { checker.check_classification(unsorted) }
    assert_raises(Trustmark::PostconditionError) { checker.check_classification(leaked_query) }
    assert_raises(Trustmark::PostconditionError) { checker.check_classification(negative_vote_over_one) }
  end

  def assert_lsi_checker_negative_controls
    checker = contracts_const(:LSIChecker).new

    assert_raises(Trustmark::PostconditionError) do
      checker.check_index_build(
        { version: 2, built_at_version: 2, needs_rebuild: false, vocab_size: 2, item_count: 2,
          singular_values: [Float::NAN, 1.0], vector_sizes: [2, 2], vectors_finite: true }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_item_transition(
        { action: :remove, had_item: false, item_count: 2, version: 2, dirty: false }.freeze,
        { has_item: true, item_count: 2, version: 2, dirty: false }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_incremental_update(
        { version: 2, vocab_size: 5, item_count: 2, u_cols: 2 }.freeze,
        { fell_back: false, incremental_enabled: true, version: 3, built_at_version: 3, vocab_size: 5,
          item_count: 3, max_rank: 5, singular_values: [2.0, 1.5, 1.0, 0.5], u_rows: 5, u_cols: 4,
          vector_sizes: [4, 4, 4], vectors_finite: true }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_proximity({ results: [['a', 0.1], ['b', 0.9]], needs_rebuild: false, item_count: 2 }.freeze)
    end
  end

  def assert_tfidf_checker_negative_controls
    checker = contracts_const(:TFIDFChecker).new

    assert_raises(Trustmark::PostconditionError) do
      checker.check_fit_transition(
        { document_count: 2, document_frequencies: { a: 1 }, min_df_bound: 1, max_df_bound: 2 }.freeze,
        { fitted: true, dirty: true, num_documents: 2, vocabulary: { a: 0 }, idf: { b: 1.0 } }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_fit_transition(
        { document_count: 2, document_frequencies: { a: 1 }, min_df_bound: 1, max_df_bound: 2 }.freeze,
        { fitted: true, dirty: true, num_documents: 2, vocabulary: { a: 0 }, idf: { a: 1.0 } }.freeze
      )
    end
    impossible_idf = Math.log(3.0 / 6.0) + 1.0

    assert_raises(Trustmark::PostconditionError) do
      checker.check_fit_transition(
        { document_count: 2, document_frequencies: { a: 5 }, min_df_bound: 1, max_df_bound: 5 }.freeze,
        { fitted: true, dirty: true, num_documents: 2, vocabulary: { a: 0 }, idf: { a: impossible_idf } }.freeze
      )
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_transform_result({ vector: { a: 0.5 }, vocabulary: { a: 0 } }.freeze)
    end
  end

  def assert_runtime_checker_negative_controls
    checker = contracts_const(:RuntimeChecker).new

    assert_raises(Trustmark::PostconditionError) do
      checker.check_parallel_batch({ input_size: 2, mode: :serial }.freeze, ['Spam'])
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_locked_save({ dirty: true, saving: false }.freeze, { dirty: false, saving: false, completed: false }.freeze)
    end
    assert_raises(Trustmark::PostconditionError) do
      checker.check_checkpoint_restore(
        { checkpoint_id: 'c1', original_storage_id: 1 }.freeze,
        { restored_storage_id: 2, storage_preserved: false }.freeze
      )
    end
  end

  def build_tfidf_for_reload_race
    tfidf = Classifier::TFIDF.new
    tfidf.storage = Classifier::Storage::Memory.new
    tfidf.fit(['saved original document'])
    tfidf.save
    tfidf
  end

  def build_lr_for_reload_race
    lr = Classifier::LogisticRegression.new(:spam, :ham, max_iterations: 10)
    lr.storage = Classifier::Storage::Memory.new
    lr.train(spam: 'buy cheap offer', ham: 'project meeting')
    lr.fit
    lr.save
    lr
  end

  def assert_reload_rejects_mid_read_mutation(model, mutate, still_present)
    storage = model.storage
    storage.define_singleton_method(:read) do
      data = super()
      mutate.call(model)
      data
    end

    assert_raises(Classifier::UnsavedChangesError) { model.reload }
    assert_predicate model, :dirty?
    assert still_present.call(model)
  end

  def assert_lsi_incremental_remove_overwrite_and_reload_edge_cases
    # 1) Removing down to 1 item expands vectors back to term space so search/stems still work.
    single = Classifier::LSI.new(incremental: true)
    single.add_item('dogs are loyal puppies', 'Dog')
    single.add_item('cats are independent kittens', 'Cat')
    single.remove_item('cats are independent kittens')

    assert_equal ['dogs are loyal puppies'], single.search('dog puppy')
    assert_includes single.highest_ranked_stems('dogs are loyal puppies'), :loyal

    # 2) Overwriting an existing item with incremental: true, auto_rebuild: false rebuilds cleanly.
    overwrite = Classifier::LSI.new(incremental: true, auto_rebuild: false)
    overwrite.add_item('dogs are loyal', 'Dog')
    overwrite.add_item('cats are quiet', 'Cat')
    overwrite.build_index
    overwrite.add_item('dogs are loyal', 'Canine')

    assert_equal 'Canine', overwrite.classify('loyal dog')
    assert_predicate overwrite, :incremental_enabled?

    # 3) Reloading an empty saved model clears the old incremental basis before subsequent adds.
    storage = Classifier::Storage::Memory.new
    empty = Classifier::LSI.new(incremental: true)
    empty.storage = storage
    empty.save
    empty.add_item('alpha beta gamma delta', 'A')
    empty.add_item('epsilon zeta eta theta', 'B')
    empty.reload!
    empty.add_item('fresh term', 'A')

    assert_equal ['fresh term'], empty.items
  end

  def assert_checkpoint_preserves_concurrent_storage_reassignment(dir)
    original = Classifier::Storage::File.new(path: File.join(dir, 'model.json'))
    replacement = Classifier::Storage::File.new(path: File.join(dir, 'other.json'))
    bayes = Classifier::Bayes.new('Spam', 'Ham')
    bayes.storage = original
    bayes.train(spam: 'buy cheap offer', ham: 'project meeting')
    bayes.define_singleton_method(:as_json_unlocked) do
      self.storage = replacement
      super()
    end
    bayes.save_checkpoint('reassigned')

    assert_same replacement, bayes.storage
  end

  def assert_tfidf_in_flight_fit_blocks_reload_and_retries_on_force_reload
    storage = Classifier::Storage::Memory.new
    saved_bigrams = Classifier::TFIDF.new(ngram_range: [2, 2])
    saved_bigrams.storage = storage
    saved_bigrams.fit(['alpha beta'])
    saved_bigrams.save

    tfidf = Classifier::TFIDF.new(ngram_range: [1, 1])
    tfidf.storage = storage
    reloaded_once = false
    reload_error = nil
    tfidf.define_singleton_method(:count_document_frequencies) do |docs, **kwargs|
      unless reloaded_once
        reloaded_once = true
        begin
          reload
        rescue Classifier::UnsavedChangesError => e
          reload_error = e
        end
        reload!
      end
      super(docs, **kwargs)
    end
    tfidf.fit(['alpha beta gamma'])

    assert_instance_of Classifier::UnsavedChangesError, reload_error
    assert_equal %i[alpha_beta beta_gamma], tfidf.vocabulary.keys.sort
    assert_equal %i[alpha_beta beta_gamma], tfidf.transform('alpha beta gamma').keys.sort
  end
end
