require_relative '../test_helper'
require_relative '../fixtures/default_tokenizer/corpus'
require 'open3'
require 'rbconfig'

# Differential parity tests comparing:
# 1. Native C extension vs pure Ruby backend across Bayes, LogisticRegression,
#    KNN, LSI (standard & incremental), and TFIDF on real repository fixtures.
# 2. Optional PackedArena present vs absent fallback on Bayes.
class DifferentialParityTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  LIB_DIR = File.join(ROOT, 'lib')

  PARITY_SCRIPT = <<~'RUBY'.freeze
    require 'json'
    require 'classifier'
    require File.expand_path('test/fixtures/default_tokenizer/corpus', ARGV.fetch(0))

    report = { 'backend' => Classifier::LSI.backend.to_s }

    # Bayes
    bayes = Classifier::Bayes.new(*DefaultTokenizerFixtures::CATEGORIES)
    DefaultTokenizerFixtures::TRAINING.each { |cat, docs| docs.each { |d| bayes.train(cat, d) } }
    report['bayes'] = DefaultTokenizerFixtures::QUERIES.to_h do |q|
      [q, { 'label' => bayes.classify(q), 'scores' => bayes.classifications(q) }]
    end

    # LogisticRegression (fixed RNG seed for identical SGD epoch order across backends)
    srand(DefaultTokenizerFixtures::SEED)
    lr = Classifier::LogisticRegression.new(*DefaultTokenizerFixtures::CATEGORIES)
    DefaultTokenizerFixtures::TRAINING.each { |cat, docs| docs.each { |d| lr.train(cat, d) } }
    lr.fit
    report['lr'] = DefaultTokenizerFixtures::QUERIES.to_h do |q|
      [q, { 'label' => lr.classify(q), 'probs' => lr.probabilities(q), 'logits' => lr.classifications(q) }]
    end

    # LSI standard
    lsi = Classifier::LSI.new(auto_rebuild: false)
    DefaultTokenizerFixtures::TRAINING.each { |cat, docs| docs.each { |d| lsi.add_item(d, cat) } }
    lsi.build_index
    report['lsi'] = {
      'singular_values' => lsi.singular_values,
      'queries' => DefaultTokenizerFixtures::QUERIES.to_h do |q|
        [q, { 'label' => lsi.classify(q), 'proximity' => lsi.proximity_array_for_content(q) }]
      end
    }

    # LSI incremental (max_rank: 5 truncates at the spectral gap 1.002 > 0.963,
    # exercising rank-shrinking reprojection on a mathematically unique subspace).
    inc = Classifier::LSI.new(auto_rebuild: false, incremental: true, max_rank: 5)
    DefaultTokenizerFixtures::TRAINING.each { |cat, docs| docs.each { |d| inc.add_item(d, cat) } }
    inc.build_index
    inc.add_item('Cheap pills offer today', 'Spam')
    report['lsi_incremental'] = {
      'singular_values' => inc.singular_values,
      'queries' => DefaultTokenizerFixtures::QUERIES.to_h do |q|
        [q, { 'label' => inc.classify(q), 'proximity' => inc.proximity_array_for_content(q) }]
      end
    }

    # KNN
    knn = Classifier::KNN.new(k: 3, weighted: true)
    DefaultTokenizerFixtures::TRAINING.each { |cat, docs| knn.add(cat => docs) }
    report['knn'] = DefaultTokenizerFixtures::QUERIES.to_h do |q|
      res = knn.classify_with_neighbors(q)
      neighbors = res[:neighbors].map { |n| { 'item' => n[:item], 'category' => n[:category]&.to_s, 'similarity' => n[:similarity] } }
      [q, {
        'label' => res[:category]&.to_s,
        'confidence' => res[:confidence],
        'votes' => res[:votes].transform_keys(&:to_s),
        'neighbors' => neighbors
      }]
    end

    # TFIDF
    tfidf = Classifier::TFIDF.new(ngram_range: [1, 2], sublinear_tf: true)
    tfidf.fit(DefaultTokenizerFixtures::TRAINING.values.flatten)
    report['tfidf'] = DefaultTokenizerFixtures::QUERIES.to_h do |q|
      [q, tfidf.transform(q).transform_keys(&:to_s)]
    end

    puts "PARITY #{JSON.generate(report)}"
  RUBY

  def test_native_and_pure_ruby_parity_on_real_fixtures
    skip 'native C extension not built' unless native_built?

    native = run_parity_child(native: true)
    ruby = run_parity_child(native: false)

    assert_equal 'native', native['backend']
    assert_equal 'ruby', ruby['backend']

    assert_bayes_and_tfidf_exact_parity(native, ruby)
    assert_lr_parity(native['lr'], ruby['lr'])
    assert_lsi_and_knn_parity(native, ruby)
  end

  def test_bayes_packed_arena_present_exact_parity
    skip 'packed_arena optional gem not installed' unless packed_arena_available?

    bayes_packed = build_fixture_bayes
    bayes_ruby = build_fixture_bayes(disable_packed: true)

    # Warm the packed scorer (builds on 2nd classification call when packed_arena is available).
    DefaultTokenizerFixtures::QUERIES.each do |query|
      2.times do
        ruby_scores = bayes_ruby.classifications(query)
        packed_scores = bayes_packed.classifications(query)

        assert_equal ruby_scores.keys, packed_scores.keys, "score keys/order diverged for #{query.inspect}"
        assert_equal ruby_scores, packed_scores, "scores diverged for #{query.inspect}"
        assert_equal bayes_ruby.classify(query), bayes_packed.classify(query), "label diverged for #{query.inspect}"
      end
    end

    assert_instance_of Classifier::Bayes::PackedInference, bayes_packed.instance_variable_get(:@packed_cache).scorer
  end

  def test_bayes_packed_arena_absent_fallback_exact_parity
    bayes_ruby = build_fixture_bayes(disable_packed: true)
    fallback = build_fixture_bayes
    fallback.define_singleton_method(:build_packed_scorer) do
      @packed_cache.disable
      false
    end

    DefaultTokenizerFixtures::QUERIES.each do |query|
      ruby_scores = bayes_ruby.classifications(query)
      fallback_scores = fallback.classifications(query)

      assert_equal ruby_scores.keys, fallback_scores.keys
      assert_equal ruby_scores, fallback_scores
      assert_equal bayes_ruby.classify(query), fallback.classify(query)
    end

    refute_instance_of Classifier::Bayes::PackedInference, fallback.instance_variable_get(:@packed_cache).scorer
  end

  private

  def packed_arena_available?
    gem 'packed_arena', Classifier::Bayes::PackedInference::PACKED_ARENA_VERSION
    require 'packed_arena'
    true
  rescue LoadError
    false
  end

  def build_fixture_bayes(disable_packed: false)
    bayes = Classifier::Bayes.new(*DefaultTokenizerFixtures::CATEGORIES)
    bayes.instance_variable_get(:@packed_cache).disable if disable_packed
    DefaultTokenizerFixtures::TRAINING.each { |cat, docs| docs.each { |doc| bayes.train(cat, doc) } }
    bayes
  end

  def native_built?
    env = { 'SUPPRESS_LSI_WARNING' => 'true', 'NATIVE_VECTOR' => nil, 'CLASSIFIER_TRUSTMARK' => '1' }
    output, status = Open3.capture2e(env, RbConfig.ruby, '-I', LIB_DIR, '-e', 'require "classifier"; print Classifier::LSI.backend')
    status.success? && output.strip == 'native'
  end

  def run_parity_child(native:)
    env = {
      'SUPPRESS_LSI_WARNING' => 'true',
      'NATIVE_VECTOR' => native ? nil : 'true',
      'CLASSIFIER_TRUSTMARK' => '1'
    }
    output, status = Open3.capture2e(env, RbConfig.ruby, '-I', LIB_DIR, '-e', PARITY_SCRIPT, ROOT)

    assert_predicate status, :success?, "parity child failed (native=#{native}):\n#{output}"
    line = output.lines.find { |l| l.start_with?('PARITY ') }

    refute_nil line, "missing PARITY line:\n#{output}"
    JSON.parse(line.delete_prefix('PARITY '))
  end

  def assert_bayes_and_tfidf_exact_parity(native, ruby)
    DefaultTokenizerFixtures::QUERIES.each do |q|
      assert_equal ruby['bayes'][q]['label'], native['bayes'][q]['label'], "Bayes label mismatch on #{q.inspect}"
      assert_equal ruby['bayes'][q]['scores'].keys, native['bayes'][q]['scores'].keys, "Bayes score keys mismatch on #{q.inspect}"
      ruby['bayes'][q]['scores'].each do |cat, score|
        assert_in_delta score, native['bayes'][q]['scores'].fetch(cat), 1e-12, "Bayes score mismatch on #{q.inspect}/#{cat}"
      end
      assert_equal ruby['tfidf'][q].keys.sort, native['tfidf'][q].keys.sort
      ruby['tfidf'][q].each do |term, weight|
        assert_in_delta weight, native['tfidf'][q].fetch(term), 1e-12
      end
    end
  end

  def assert_lr_parity(native_lr, ruby_lr)
    DefaultTokenizerFixtures::QUERIES.each do |q|
      assert_equal ruby_lr[q]['label'], native_lr[q]['label'], "LR label mismatch on #{q.inspect}"
      assert_equal ruby_lr[q]['probs'].keys, native_lr[q]['probs'].keys, "LR prob keys mismatch on #{q.inspect}"
      assert_equal ruby_lr[q]['logits'].keys, native_lr[q]['logits'].keys, "LR logit keys mismatch on #{q.inspect}"
      ruby_lr[q]['probs'].each do |cat, prob|
        assert_in_delta prob, native_lr[q]['probs'].fetch(cat), 1e-9, "LR prob mismatch on #{q.inspect}/#{cat}"
      end
      ruby_lr[q]['logits'].each do |cat, logit|
        assert_in_delta logit, native_lr[q]['logits'].fetch(cat), 1e-9, "LR logit mismatch on #{q.inspect}/#{cat}"
      end
    end
  end

  def assert_lsi_and_knn_parity(native, ruby)
    %w[lsi lsi_incremental].each { |key| assert_lsi_parity(native[key], ruby[key], key) }
    assert_knn_parity(native['knn'], ruby['knn'])
  end

  def assert_lsi_parity(native_lsi, ruby_lsi, key)
    assert_equal ruby_lsi['singular_values'].size, native_lsi['singular_values'].size
    ruby_lsi['singular_values'].zip(native_lsi['singular_values']).each do |r_sv, n_sv|
      assert_in_delta r_sv, n_sv, 1e-6, "#{key} singular value mismatch"
    end
    DefaultTokenizerFixtures::QUERIES.each do |q|
      assert_equal ruby_lsi['queries'][q]['label'], native_lsi['queries'][q]['label'], "#{key} label mismatch on #{q.inspect}"
      ruby_prox = ruby_lsi['queries'][q]['proximity']
      native_prox = native_lsi['queries'][q]['proximity']

      assert_proximity_parity(ruby_prox, native_prox, "#{key} on #{q.inspect}")
    end
  end

  def assert_proximity_parity(ruby_prox, native_prox, label)
    assert_equal ruby_prox.size, native_prox.size, "#{label} proximity size mismatch"
    assert_equal ruby_prox.map(&:first).sort, native_prox.map(&:first).sort, "#{label} proximity docs mismatch"
    native_scores = native_prox.to_h
    native_positions = native_prox.each_with_index.to_h { |(doc, _score), idx| [doc, idx] }

    ruby_prox.each { |doc, score| assert_in_delta score, native_scores.fetch(doc), 1e-6, "#{label} score mismatch" }
    ruby_prox.each_cons(2) do |(left_doc, left_score), (right_doc, right_score)|
      next if (left_score - right_score).abs <= 1e-6

      assert_operator native_positions.fetch(left_doc), :<, native_positions.fetch(right_doc),
                      "#{label} non-tied order mismatch: #{left_doc.inspect} vs #{right_doc.inspect}"
    end
  end

  def assert_knn_parity(native_knn, ruby_knn)
    DefaultTokenizerFixtures::QUERIES.each do |q|
      r = ruby_knn[q]
      n = native_knn[q]

      assert_equal r['label'], n['label'], "KNN label mismatch on #{q.inspect}"
      assert_in_delta r['confidence'], n['confidence'], 1e-6
      assert_equal r['votes'].keys.sort, n['votes'].keys.sort, "KNN vote keys mismatch on #{q.inspect}"
      r['votes'].each { |cat, vote| assert_in_delta vote, n['votes'].fetch(cat), 1e-6 }
      assert_knn_neighbors_parity(r['neighbors'], n['neighbors'], q)
    end
  end

  def assert_knn_neighbors_parity(ruby_neighbors, native_neighbors, query)
    assert_equal ruby_neighbors.size, native_neighbors.size, "KNN neighbor count mismatch on #{query.inspect}"
    ruby_neighbors.zip(native_neighbors).each do |rn, nn|
      assert_in_delta rn['similarity'], nn['similarity'], 1e-6, "KNN similarity sequence mismatch on #{query.inspect}"
    end
    cutoff = ruby_neighbors.last&.fetch('similarity')
    return unless cutoff

    native_by_item = native_neighbors.to_h { |nb| [nb['item'], nb] }
    ruby_neighbors.each do |rn|
      next if (rn['similarity'] - cutoff).abs <= 1e-6

      nn = native_by_item.fetch(rn['item'])

      assert_equal rn['category'], nn['category'], "KNN neighbor category mismatch on #{query.inspect}"
      assert_in_delta rn['similarity'], nn['similarity'], 1e-6
    end
  end
end
