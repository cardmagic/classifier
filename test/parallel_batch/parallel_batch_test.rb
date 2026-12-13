require_relative '../classify_batch_helper'
require 'open3'
require 'rbconfig'

class ParallelBatchTest < Minitest::Test
  include ClassifyBatchHelper

  # The stemmer runs only on the main Ractor (its C extension is not declared
  # Ractor-safe, and the pure-Ruby copy refuses too), so the built-in
  # pipeline cannot run in a worker. This confirms it on the running Ruby.
  def test_stem_raises_outside_the_main_ractor
    ractor = Ractor.new do
      'running'.stem
      'no error'
    rescue Ractor::UnsafeError => e
      e.class.name
    end

    assert_equal 'Ractor::UnsafeError', ractor.public_send(Classifier::ParallelBatch.ractor_api)
  end

  def test_ractor_api_matches_the_running_ruby
    expected = Gem::Version.new(RUBY_VERSION) >= Gem::Version.new('4.0') ? :value : :take

    assert_equal expected, Classifier::ParallelBatch.ractor_api
    assert_equal Gem::Version.new(RUBY_VERSION) >= Gem::Version.new('3.3'), Classifier::ParallelBatch.available?
  end

  def test_ruby_gate
    with_seam(:ruby_version, '3.2.9') { refute_predicate Classifier::ParallelBatch, :available? }
    with_seam(:ruby_version, '3.3.0') { assert_predicate Classifier::ParallelBatch, :available? }
    with_seam(:ractor_api, nil) { refute_predicate Classifier::ParallelBatch, :available? }
  end

  def test_full_parallel_gate
    expected = Gem::Version.new(RUBY_VERSION) >= Gem::Version.new('4.0')

    assert_equal expected, Classifier::ParallelBatch.full_parallel_supported?
    with_seam(:ruby_version, '3.4.9') { refute_predicate Classifier::ParallelBatch, :full_parallel_supported? }
    with_seam(:ractor_api, nil) { refute_predicate Classifier::ParallelBatch, :full_parallel_supported? }
    with_seam(:ractor_api, :take) { refute_predicate Classifier::ParallelBatch, :full_parallel_supported? }
  end

  def test_require_creates_no_ractor_and_prints_no_ractor_warning
    lib = File.expand_path('../../lib', __dir__)
    script = 'require "classifier"; b = Classifier::Bayes.new(:a, :b); b.train(a: "x", b: "y"); ' \
             'b.classify_batch(%w[x y] * 100); print Ractor.count'
    out, err, status = Open3.capture3({ 'SUPPRESS_LSI_WARNING' => 'true' }, RbConfig.ruby, '-I', lib, '-e', script)

    assert_predicate status, :success?, err
    assert_equal '1', out
    refute_match(/Ractor/, err)
  end

  def test_default_workers
    assert_includes 1..Classifier::ParallelBatch::MAX_DEFAULT_WORKERS, Classifier::ParallelBatch.default_workers
  end

  def test_worker_constants_are_shareable
    [Classifier::LogisticRegression::FEATURE_SCALINGS, Classifier::ParallelBatch,
     Classifier::Bayes, Classifier::LogisticRegression, Classifier::Tokenizer].each do |constant|
      assert Ractor.shareable?(constant), "#{constant.inspect[0, 40]} is not shareable"
    end
  end
end
