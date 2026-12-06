require 'minitest/autorun'
require_relative '../../benchmarks/lib/g4/report'

class ReportTest < Minitest::Test
  def test_shows_peak_rss_in_megabytes_for_each_training_run
    markdown = G4::Report.markdown(results)

    assert_includes markdown, '| Train s | Peak RSS MB | Predict ms/item | Unclassified |'
    assert_includes markdown, '| 1.50 | 812.3 | 1.000 | 0 |'
  end

  def test_marks_a_peak_that_covers_the_whole_process
    markdown = G4::Report.markdown(results(test: { peak_rss_since: 'process_start' }))

    assert_includes markdown, '| 812.3 (since process start) |'
  end

  def test_shows_not_measured_when_peak_rss_is_missing
    markdown = G4::Report.markdown(results(test: { peak_rss_bytes: nil, peak_rss_since: nil }))

    assert_includes markdown, '| 1.50 | n/a | 1.000 | 0 |'
  end

  def test_says_lsi_used_the_full_training_set_without_a_cap
    markdown = G4::Report.markdown(results(options: { lsi_train_cap: nil }))

    assert_includes markdown, 'LSI was trained on the full training set and scored on the full test set.'
    refute_includes markdown, 'at most all'
  end

  def test_keeps_the_sample_note_with_a_cap
    markdown = G4::Report.markdown(results(options: { lsi_train_cap: 500 }))

    assert_includes markdown, 'LSI was trained on a stratified sample of at most 500 training documents'
  end

  def test_names_the_published_gem_as_the_source_by_default
    markdown = G4::Report.markdown(results)

    assert_includes markdown, '# G4 baseline: classifier 2.7.2 (2026-12-05)'
    assert_includes markdown, '| classifier gem | 2.7.2 (RubyGems, /gems/classifier-2.7.2) |'
  end

  def test_names_the_checkout_as_the_source_when_the_run_loaded_it
    markdown = G4::Report.markdown(results(environment: checkout))

    assert_includes markdown, '# G4 results: classifier 2.7.2 checkout abcdef1 (2026-12-05)'
    assert_includes markdown, '| classifier gem | 2.7.2 (this checkout, /repo) |'
  end

  def test_has_no_tokenizer_row_or_term_wording_without_the_option
    markdown = G4::Report.markdown(results)

    refute_match(/Tokenizer/, markdown)
    assert_match(/3 stems x 2 documents/, markdown)
  end

  def test_records_the_tokenizer_when_given
    markdown = G4::Report.markdown(results(environment: { tokenizer: 'ngram:1-2' }, options: { tokenizer: 'ngram:1-2' }))

    assert_match(/\| Tokenizer \| ngram:1-2 \(`Classifier::Tokenizer::NGram` over `Classifier::Tokenizer::Default`\) \|/,
                 markdown)
    assert_match(/3 tokenizer terms x 2 documents/, markdown)
  end

  def test_records_an_explicit_default_tokenizer
    markdown = G4::Report.markdown(results(environment: { tokenizer: 'default' }, options: { tokenizer: 'default' }))

    assert_match(/\| Tokenizer \| default \(the classifier's built-in pipeline\) \|/, markdown)
    assert_match(/3 stems x 2 documents/, markdown)
  end

  private

  def checkout
    { classifier_source: 'checkout', classifier_gem_path: '/repo' }
  end

  def results(environment: {}, options: {}, test: {})
    { environment: base_environment.merge(environment), options: { lsi_train_cap: nil }.merge(options),
      datasets: [{ name: '20 Newsgroups', source: 'source', archive_sha256: 'sha', split: 'bydate',
                   train_size: 2, test_size: 2,
                   lsi_full_matrix: { documents: 2, terms: 3, dense_cells: 6, dense_float64_bytes: 48 },
                   results: [{ algorithm: 'lsi', test: base_test.merge(test) }] }] }
  end

  def base_environment
    { date: '2026-12-05T00:00:00Z', ruby: 'ruby', classifier_source: 'rubygems', classifier_gem: '2.7.2',
      classifier_gem_path: '/gems/classifier-2.7.2', fast_stemmer_gem: '1.0.2', lsi_backend: 'native', seed: 42,
      os: 'os', cpu: 'cpu', cpus: 1, script_git_sha: 'abcdef1234567', script_tree_clean: true, total_seconds: 1.0 }
  end

  def base_test
    scores = { precision: 0.5, recall: 0.5, f1: 0.5, support: 1 }
    { accuracy: 0.5, macro_f1: 0.5, per_class: { 'a' => scores, 'b' => scores },
      confusion: { 'a' => { 'a' => 1, 'b' => 0, '(none)' => 0 }, 'b' => { 'a' => 1, 'b' => 0, '(none)' => 0 } },
      unclassified: 0, train_size: 2, test_size: 2, train_seconds: 1.5, predict_seconds_per_item: 0.001,
      start_rss_bytes: 100_000_000, peak_rss_bytes: 812_345_678, peak_rss_since: 'training_start' }
  end
end
