require_relative '../test_helper'
require 'open3'
require 'rbconfig'

class TrustmarkModeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  HELPERS = %i[increment_document_count decrement_document_count removable_word_count].freeze

  def test_trustmark_is_development_only
    spec = Gem::Specification.load(File.join(ROOT, 'classifier.gemspec'))

    refute_includes spec.runtime_dependencies.map(&:name), 'trustmark'
    assert_includes spec.development_dependencies.map(&:name), 'trustmark'
  end

  def test_consumer_does_not_load_or_wrap_trustmark
    script = <<~RUBY_SOURCE
      require 'classifier'
      abort 'Trustmark loaded' if defined?(::Trustmark)
      #{ordinary_helpers_script}
    RUBY_SOURCE
    assert_consumer_script_succeeds(script)
  end

  def test_app_using_trustmark_elsewhere_does_not_enable_classifier_checks
    script = <<~RUBY_SOURCE
      require 'trustmark'
      require 'classifier'
      #{ordinary_helpers_script}
    RUBY_SOURCE
    assert_consumer_script_succeeds(script)
  end

  def test_repository_tests_use_the_real_contracts
    assert_equal HELPERS.sort, Classifier::Bayes.trustmark_contracts.keys.sort
    HELPERS.each do |name|
      path = Classifier::Bayes.instance_method(name).source_location.first

      assert_match(%r{trustmark[^/]*/lib/trustmark\.rb\z}, path)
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
end
