require_relative '../test_helper'
require 'open3'
require 'rbconfig'

class TrustmarkModeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  PROVED_OWNERS = {
    'Classifier::Bayes' => %i[increment_document_count decrement_document_count removable_word_count
                              decrement_word_total effective_vocab_size],
    'Classifier::Bayes::PackedLayoutMath' => %i[positive_row_width packed_row_width packed_row_capacity packed_padding_count],
    'Classifier::LSI::IndexMath' => %i[max_svd_rank positive_cutoff_count bounded_cutoff_index
                                       effective_vote_window bounded_vote_limit truncated_rank],
    'Classifier::KNN::NeighborMath' => %i[neighbor_result_limit release_in_flight_count],
    'Classifier::ParallelBatch::PartitionMath' => %i[positive_worker_count clamped_default_workers
                                                     bounded_worker_count slice_end_index],
    'Classifier::TFIDF::TermMath' => %i[ngram_window_count]
  }.freeze

  def test_trustmark_is_development_only
    spec = Gem::Specification.load(File.join(ROOT, 'classifier.gemspec'))

    refute_includes spec.runtime_dependencies.map(&:name), 'trustmark'
    refute_includes spec.runtime_dependencies.map(&:name), 'trustmark-runtime'
    assert_includes spec.development_dependencies.map(&:name), 'trustmark'
  end

  def test_consumer_does_not_load_or_wrap_trustmark
    script = <<~RUBY_SOURCE
      require 'classifier'
      abort 'Trustmark loaded' if defined?(::Trustmark)
      abort 'Prism loaded' if defined?(::Prism)
      loaded_checkers = $LOADED_FEATURES.grep(%r{/classifier/contracts/})
      abort "checker files loaded in consumer mode: " + loaded_checkers.inspect unless loaded_checkers.empty?
      #{ordinary_helpers_script}
    RUBY_SOURCE
    assert_consumer_script_succeeds(script)
  end

  def test_app_using_full_trustmark_before_classifier_does_not_enable_classifier_checks
    script = <<~RUBY_SOURCE
      require 'trustmark'
      class AppModel
        extend ::Trustmark
        contract do
          inputs n: Integer
          returns Integer
          requires { |n| n >= 0 }
          ensures { |n, r| r == n + 1 }
        end
        def bump(n) = n + 1
      end
      require 'classifier'
      abort 'app contract disabled' unless AppModel.trustmark_enabled?
      begin
        AppModel.new.bump(-1)
        abort 'app precondition did not fire'
      rescue ::Trustmark::PreconditionError
        nil
      end
      #{ordinary_helpers_script}
    RUBY_SOURCE
    assert_consumer_script_succeeds(script)
  end

  def test_app_enabling_trustmark_runtime_before_classifier_does_not_enable_classifier_checks
    script = <<~RUBY_SOURCE
      require 'trustmark-runtime'
      ::Trustmark.enable!
      class AppModel
        extend ::Trustmark
        contract { requires { |n| n > 0 } }
        def keep(n) = n
      end
      require 'classifier'
      abort 'app contract disabled' unless AppModel.trustmark_enabled?
      abort 'Prism loaded' if defined?(::Prism)
      begin
        AppModel.new.keep(0)
        abort 'app precondition did not fire'
      rescue ::Trustmark::PreconditionError
        nil
      end
      #{ordinary_helpers_script}
    RUBY_SOURCE
    assert_consumer_script_succeeds(script)
  end

  def test_app_requiring_trustmark_after_classifier_does_not_enable_classifier_checks
    script = <<~RUBY_SOURCE
      require 'classifier'
      require 'trustmark'
      abort 'app Trustmark not enabled' unless ::Trustmark.enabled?
      #{ordinary_helpers_script}
    RUBY_SOURCE
    assert_consumer_script_succeeds(script)
  end

  def test_checked_mode_uses_runtime_only_without_loading_prism_or_verifier
    script = <<~RUBY_SOURCE
      require 'classifier'
      abort 'Trustmark not loaded' unless defined?(::Trustmark)
      abort 'Classifier::Bayes not enabled' unless Classifier::Bayes.trustmark_enabled?
      abort 'Prism should not load in checked runtime mode' if defined?(::Prism)
      abort 'Verifier should not load in checked runtime mode' if defined?(::Trustmark::Verifier)
    RUBY_SOURCE
    assert_checked_script_succeeds(script)
  end

  def test_checked_mode_does_not_suppress_subsequent_host_require_trustmark
    script = <<~RUBY_SOURCE
      require 'trustmark-runtime'
      require 'classifier'
      require 'trustmark'
      abort 'host Trustmark was silently disabled' unless ::Trustmark.enabled?
      class HostCheckedModel
        extend ::Trustmark
        contract { requires { |n| n > 0 } }
        def positive(n) = n
      end
      abort 'host model should be checked' unless HostCheckedModel.trustmark_enabled?
      begin
        HostCheckedModel.new.positive(-1)
        abort 'host precondition did not fire'
      rescue ::Trustmark::PreconditionError
        nil
      end
    RUBY_SOURCE
    assert_checked_script_succeeds(script)
  end

  def test_repository_tests_use_the_real_contracts
    PROVED_OWNERS.each do |owner_name, methods|
      owner = Object.const_get(owner_name)

      assert_predicate owner, :trustmark_enabled?, "#{owner_name} should be enabled"
      assert_equal methods.sort, owner.trustmark_contracts.keys.sort
      methods.each do |name|
        path = owner.instance_method(name).source_location.first

        assert_match(%r{trustmark-runtime[^/]*/lib/trustmark/runtime\.rb\z}, path, "#{owner_name}##{name} not wrapped")
      end
    end
  end

  private

  def ordinary_helpers_script
    <<~RUBY_SOURCE
      #{PROVED_OWNERS.inspect}.each do |owner_name, methods|
        owner = Object.const_get(owner_name)
        abort "runtime hooks installed on " + owner_name if owner.respond_to?(:trustmark_contracts)
        methods.each do |name|
          path = owner.instance_method(name).source_location.first
          abort "wrapped method: " + owner_name + "#" + name.to_s unless path.include?('/lib/classifier/')
        end
      end
      bayes = Classifier::Bayes.new('Spam', 'Ham')
      bayes.train(spam: 'apple', ham: 'banana')
      bayes.untrain(spam: 'apple apple')
      abort 'incorrect bayes untraining' unless bayes.instance_variable_get(:@total_words) == 1
      lr = Classifier::LogisticRegression.new(:spam, :ham)
      lr.train(spam: 'buy cheap', ham: 'project meeting')
      lr.fit
      abort 'incorrect lr classify' unless %w[Spam Ham].include?(lr.classify('cheap'))
      knn = Classifier::KNN.new(k: 2)
      knn.add(spam: 'buy cheap', ham: 'project meeting')
      abort 'incorrect knn classify' unless %w[spam ham].include?(knn.classify('cheap'))
      lsi = Classifier::LSI.new
      lsi.add(spam: 'buy cheap', ham: 'project meeting')
      abort 'incorrect lsi classify' unless %w[spam ham].include?(lsi.classify('cheap'))
      tfidf = Classifier::TFIDF.new(ngram_range: [1, 2])
      tfidf.fit(['buy cheap offer', 'project meeting notes'])
      abort 'incorrect tfidf transform' if tfidf.transform('cheap offer').empty?
      abort 'solver loaded' if defined?(::Trustmark::Verifier)
    RUBY_SOURCE
  end

  def assert_consumer_script_succeeds(script)
    output, status = Open3.capture2e({ 'CLASSIFIER_TRUSTMARK' => nil }, RbConfig.ruby, '-I', File.join(ROOT, 'lib'), '-e', script)

    assert_predicate status, :success?, output
  end

  def assert_checked_script_succeeds(script)
    output, status = Open3.capture2e({ 'CLASSIFIER_TRUSTMARK' => '1' }, RbConfig.ruby, '-I', File.join(ROOT, 'lib'), '-e', script)

    assert_predicate status, :success?, output
  end
end
