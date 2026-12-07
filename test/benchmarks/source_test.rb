require 'minitest/autorun'
require_relative '../../benchmarks/lib/g4/source'

class SourceTest < Minitest::Test
  LIB = '/repo/lib'.freeze

  def test_names_result_files_after_the_published_version
    environment = { date: '2026-12-05T00:00:00Z', classifier_source: 'rubygems', classifier_gem: '2.7.2' }

    assert_equal '2026-12-05-classifier-2.7.2', G4::Source.file_stem(environment)
  end

  def test_names_result_files_after_the_checkout_commit
    environment = { date: '2026-12-05T00:00:00Z', classifier_source: 'checkout', classifier_gem: '2.7.2',
                    script_git_sha: 'abcdef1234567' }

    assert_equal '2026-12-05-classifier-checkout-abcdef1', G4::Source.file_stem(environment)
  end

  def test_keeps_the_checkout_file_name_for_the_default_tokenizer
    environment = { date: '2026-12-05T00:00:00Z', classifier_source: 'checkout', script_git_sha: 'abcdef1234567',
                    tokenizer: 'default' }

    assert_equal '2026-12-05-classifier-checkout-abcdef1', G4::Source.file_stem(environment)
  end

  def test_names_non_default_tokenizer_result_files_distinctly
    environment = { date: '2026-12-05T00:00:00Z', classifier_source: 'checkout', classifier_gem: '2.7.2',
                    script_git_sha: 'abcdef1234567', tokenizer: 'ngram:1-2' }

    assert_equal '2026-12-05-classifier-checkout-abcdef1-tokenizer-ngram-1-2', G4::Source.file_stem(environment)
    assert_equal 'G4 results: classifier 2.7.2 checkout abcdef1, tokenizer ngram:1-2', G4::Source.title(environment)
  end

  def test_ends_calibration_result_file_names_with_calibration
    published = { date: '2026-12-05T00:00:00Z', classifier_source: 'rubygems', classifier_gem: '2.7.2' }
    checkout = { date: '2026-12-05T00:00:00Z', classifier_source: 'checkout', script_git_sha: 'abcdef1234567' }

    assert_equal '2026-12-05-classifier-2.7.2-calibration', G4::Source.file_stem(published, calibration: true)
    assert_equal '2026-12-05-classifier-checkout-abcdef1-calibration', G4::Source.file_stem(checkout, calibration: true)
    assert_equal '2026-12-05-classifier-checkout-abcdef1-tokenizer-ngram-1-2-calibration',
                 G4::Source.file_stem(checkout.merge(tokenizer: 'ngram:1-2'), calibration: true)
  end

  def test_accepts_ruby_and_native_code_from_the_checkout
    features = ["#{LIB}/classifier.rb", "#{LIB}/classifier/classifier_ext.bundle"]

    assert_nil G4::Source.checkout_error(LIB, features: features, backend: :native)
  end

  def test_accepts_the_pure_ruby_backend_without_a_native_extension
    assert_nil G4::Source.checkout_error(LIB, features: ["#{LIB}/classifier.rb"], backend: :ruby)
  end

  def test_rejects_ruby_code_from_the_published_gem
    features = ['/gems/classifier-2.7.2/lib/classifier.rb']

    error = G4::Source.checkout_error(LIB, features: features, backend: :ruby)

    assert_match %r{classifier loaded from /gems/classifier-2\.7\.2/lib/classifier\.rb, not #{LIB}}, error
  end

  def test_rejects_a_native_extension_from_the_published_gem
    features = ["#{LIB}/classifier.rb", '/gems/classifier-2.7.2/lib/classifier/classifier_ext.so']

    error = G4::Source.checkout_error(LIB, features: features, backend: :native)

    assert_match %r{native extension loaded from /gems/classifier-2\.7\.2}, error
    assert_match(/bundle exec rake compile/, error)
  end
end
