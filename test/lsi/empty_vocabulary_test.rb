require_relative '../test_helper'
require_relative '../support/deadline_ruby'

class EmptyVocabularyTest < Minitest::Test
  include DeadlineRuby

  QUERIES = ['the and of', 'ruby', ''].freeze
  DIMENSION_MISMATCH = { 'error' => 'ExceptionForMatrix::ErrDimensionMismatch' }.freeze

  LSI_REPORT = <<~RUBY.freeze
    require 'classifier'

    def outcome
      { 'value' => yield }
    rescue StandardError => e
      { 'error' => e.class.name }
    end

    options = JSON.parse(ARGV.fetch(0), symbolize_names: true)
    documents = JSON.parse(ARGV.fetch(1), symbolize_names: true)
    queries = JSON.parse(ARGV.fetch(2))
    lsi = Classifier::LSI.new(options)
    lsi.add(**documents)
    lsi.build_index unless lsi.auto_rebuild
    nodes = lsi.instance_variable_get(:@items)
    print JSON.generate(
      'backend' => Classifier::LSI.backend.to_s,
      'singular_values' => lsi.singular_values,
      'lsi_vectors' => nodes.transform_values { |node| node.lsi_vector&.to_a },
      'lsi_norms' => nodes.transform_values { |node| node.lsi_norm&.to_a },
      'classify' => queries.to_h { |query| [query, outcome { lsi.classify(query) }] },
      'classify_with_confidence' => queries.to_h { |query| [query, outcome { lsi.classify_with_confidence(query) }] },
      'search' => queries.to_h { |query| [query, outcome { lsi.search(query) }] }
    )
  RUBY

  def test_skip_word_documents_build_an_empty_index
    report = lsi_report({}, a: 'the and of', b: 'to is in')

    assert_equal empty_index_report(['to is in', 'the and of']), report
  end

  def test_short_word_documents_build_an_empty_index
    report = lsi_report({}, a: 'ab cd', b: 'ef gh')

    assert_equal empty_index_report(['ef gh', 'ab cd']), report
  end

  def test_whitespace_documents_build_an_empty_index
    report = lsi_report({}, a: ' ', b: '  ')

    assert_equal empty_index_report(['  ', ' ']), report
  end

  def test_punctuation_documents_build_an_empty_index
    report = lsi_report({}, a: '...', b: '!!!')

    assert_equal empty_index_report(['!!!', '...']), report
  end

  def test_explicit_build_index_builds_an_empty_index
    report = lsi_report({ auto_rebuild: false }, a: 'the and of', b: 'to is in')

    assert_equal empty_index_report(['to is in', 'the and of']), report
  end

  def test_incremental_mode_builds_an_empty_index
    report = lsi_report({ incremental: true }, a: 'the and of', b: 'to is in')
    expected = empty_index_report(['to is in', 'the and of'])
    %w[classify classify_with_confidence search].each do |operation|
      expected[operation].merge!('ruby' => DIMENSION_MISMATCH, '' => DIMENSION_MISMATCH)
    end

    assert_equal expected, report
  end

  def test_single_skip_word_document_finishes
    report = lsi_report({}, a: 'the and of')

    assert_equal QUERIES.to_h { |query| [query, { 'value' => 'a' }] }, report['classify']
  end

  def test_skip_word_document_beside_a_normal_document_finishes
    report = lsi_report({}, a: 'the and of', b: 'ruby programming language')
    expected = { 'the and of' => { 'value' => 'a' }, 'ruby' => { 'value' => 'b' }, '' => { 'value' => 'a' } }

    assert_equal expected, report['classify']
  end

  def test_duplicate_empty_documents_finish
    report = lsi_report({}, a: '', b: '')

    assert_equal QUERIES.to_h { |query| [query, { 'value' => 'b' }] }, report['classify']
  end

  private

  def lsi_report(options, documents)
    arguments = [options, documents, QUERIES].map { |argument| JSON.generate(argument) }
    finished_report(run_ruby_with_deadline(LSI_REPORT, *arguments))
  end

  def empty_index_report(search_order)
    {
      'singular_values' => [],
      'lsi_vectors' => search_order.to_h { |item| [item, []] },
      'lsi_norms' => search_order.to_h { |item| [item, []] },
      'classify' => QUERIES.to_h { |query| [query, { 'value' => 'a' }] },
      'classify_with_confidence' => QUERIES.to_h { |query| [query, { 'value' => [nil, nil] }] },
      'search' => QUERIES.to_h { |query| [query, { 'value' => search_order }] }
    }
  end
end
