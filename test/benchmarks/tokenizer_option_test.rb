require 'minitest/autorun'
require_relative '../test_helper'
require_relative '../../benchmarks/lib/g4/tokenizer_option'

class TokenizerOptionTest < Minitest::Test
  def test_accepts_default_and_ngram_ranges
    assert_nil G4::TokenizerOption.error('default')
    assert_nil G4::TokenizerOption.error('ngram:1-2')
    assert_nil G4::TokenizerOption.error('ngram:2-2')
  end

  def test_rejects_unknown_names_and_bad_ranges
    assert_match(/Unknown --tokenizer "bigram"/, G4::TokenizerOption.error('bigram'))
    assert_match(/Unknown --tokenizer/, G4::TokenizerOption.error('ngram:1'))
    assert_match(/1 <= MIN <= MAX/, G4::TokenizerOption.error('ngram:2-1'))
    assert_match(/1 <= MIN <= MAX/, G4::TokenizerOption.error('ngram:0-2'))
  end

  def test_default_passes_no_constructor_keywords
    assert_empty G4::TokenizerOption.model_options(nil)
    assert_empty G4::TokenizerOption.model_options('default')
  end

  def test_ngram_builds_ngram_over_default
    tokenizer = G4::TokenizerOption.model_options('ngram:1-2').fetch(:tokenizer)

    assert_instance_of Classifier::Tokenizer::NGram, tokenizer
    assert_equal [1, 2], tokenizer.range
    assert_instance_of Classifier::Tokenizer::Default, tokenizer.base
  end

  def test_only_non_default_runs_get_a_file_suffix
    assert_nil G4::TokenizerOption.file_suffix(nil)
    assert_nil G4::TokenizerOption.file_suffix('default')
    assert_equal 'tokenizer-ngram-1-2', G4::TokenizerOption.file_suffix('ngram:1-2')
  end
end
