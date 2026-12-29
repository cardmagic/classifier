require_relative '../test_helper'
require 'open3'
require 'rbconfig'

class TrustmarkModeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  HELPERS = %i[increment_document_count decrement_document_count removable_word_count].freeze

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

  def test_checked_mode_preserves_host_app_explicit_trustmark_disable
    script = <<~RUBY_SOURCE
      require 'trustmark-runtime'
      ::Trustmark.disable!
      require 'classifier'
      abort 'Classifier::Bayes should be checked' unless Classifier::Bayes.trustmark_enabled?
      abort 'host Trustmark.disable! was overwritten' if ::Trustmark.enabled?
      class HostInertModel
        extend ::Trustmark
        contract { raise 'must stay inert' }
        def ok(x) = x
      end
      abort 'host model should be inert' if HostInertModel.trustmark_enabled?
      abort 'host model failed' unless HostInertModel.new.ok(42) == 42
    RUBY_SOURCE
    assert_checked_script_succeeds(script)
  end

  def test_repository_tests_use_the_real_contracts
    assert_predicate Classifier::Bayes, :trustmark_enabled?
    HELPERS.each do |name|
      assert_includes Classifier::Bayes.trustmark_contracts.keys, name
      path = Classifier::Bayes.instance_method(name).source_location.first

      assert_match(%r{trustmark-runtime[^/]*/lib/trustmark/runtime\.rb\z}, path)
    end
  end

  private

  def ordinary_helpers_script
    <<~RUBY_SOURCE
      abort 'runtime hooks installed' if Classifier::Bayes.respond_to?(:trustmark_contracts)
      #{HELPERS.inspect}.each do |name|
        path = Classifier::Bayes.instance_method(name).source_location.first
        abort "wrapped method: " + name.to_s unless path.end_with?('/classifier/bayes.rb')
      end
      c = Classifier::Bayes.new('Spam')
      c.train spam: 'apple'
      c.untrain spam: 'apple apple'
      abort 'incorrect untraining' unless c.instance_variable_get(:@total_words).zero?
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
