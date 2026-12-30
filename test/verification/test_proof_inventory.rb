require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'trustmark/verifier'

class TrustmarkProofInventoryTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  PROOF_FILES = {
    'lib/classifier/bayes.rb' => %w[
      Classifier::Bayes#increment_document_count
      Classifier::Bayes#decrement_document_count
      Classifier::Bayes#removable_word_count
      Classifier::Bayes#decrement_word_total
      Classifier::Bayes#effective_vocab_size
    ],
    'lib/classifier/bayes/packed_layout_math.rb' => %w[
      Classifier::Bayes::PackedLayoutMath#positive_row_width
      Classifier::Bayes::PackedLayoutMath#packed_row_width
      Classifier::Bayes::PackedLayoutMath#packed_row_capacity
      Classifier::Bayes::PackedLayoutMath#packed_padding_count
    ],
    'lib/classifier/lsi/index_math.rb' => %w[
      Classifier::LSI::IndexMath#max_svd_rank
      Classifier::LSI::IndexMath#positive_cutoff_count
      Classifier::LSI::IndexMath#bounded_cutoff_index
      Classifier::LSI::IndexMath#effective_vote_window
      Classifier::LSI::IndexMath#bounded_vote_limit
      Classifier::LSI::IndexMath#truncated_rank
    ],
    'lib/classifier/knn/neighbor_math.rb' => %w[
      Classifier::KNN::NeighborMath#neighbor_result_limit
      Classifier::KNN::NeighborMath#release_in_flight_count
    ],
    'lib/classifier/parallel_batch/partition_math.rb' => %w[
      Classifier::ParallelBatch::PartitionMath#positive_worker_count
      Classifier::ParallelBatch::PartitionMath#clamped_default_workers
      Classifier::ParallelBatch::PartitionMath#bounded_worker_count
      Classifier::ParallelBatch::PartitionMath#slice_end_index
    ],
    'lib/classifier/tfidf/term_math.rb' => %w[
      Classifier::TFIDF::TermMath#ngram_window_count
    ]
  }.freeze

  def test_all_expected_proofs_are_proved_in_production_sources
    PROOF_FILES.each do |relative_path, expected|
      results = verifier.source(read_source(relative_path))

      assert_equal expected.sort, results.map(&:name).sort, "proof inventory mismatch for #{relative_path}"
      results.each { |result| assert_equal :proved, result.status, "#{result.name}: #{result.detail}" }
    end
  end

  def test_cli_fails_closed_when_an_expected_proof_is_missing_or_unexpected
    trustmark_bin = Gem.bin_path('trustmark', 'trustmark')
    args = [RbConfig.ruby, trustmark_bin, 'verify',
            '--expect', 'Classifier::TFIDF::TermMath#ngram_window_count',
            '--expect', 'Classifier::TFIDF::TermMath#nonexistent_helper',
            File.join(ROOT, 'lib/classifier/tfidf/term_math.rb')]
    output, status = Open3.capture2e(*args)

    refute_predicate status, :success?, 'CLI must fail when an expected proof is missing'
    assert_match(/Proof inventory mismatch/, output)
  end

  def test_vacuous_precondition_is_rejected
    source = <<~RUBY
      module Classifier
        class VacuousProbe
          extend Trustmark
          contract do
            inputs n: Integer
            returns Integer
            requires { |n| n > 5 && n < 3 }
            ensures { |n, result| result == n }
            pure
          end
          def impossible(n)
            n
          end
        end
      end
    RUBY
    result = verifier.source(source).first

    assert_equal :vacuous, result.status, result.detail
  end

  def test_decrement_word_total_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/bayes.rb', 'Classifier::Bayes#decrement_word_total', 'decrement_word_total', 'current - removed'
    )
  end

  def test_effective_vocab_size_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/bayes.rb', 'Classifier::Bayes#effective_vocab_size', 'effective_vocab_size', 'unique_words'
    )
  end

  def test_positive_row_width_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/bayes/packed_layout_math.rb', 'Classifier::Bayes::PackedLayoutMath#positive_row_width',
      'positive_row_width', 'category_count'
    )
  end

  def test_packed_row_width_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/bayes/packed_layout_math.rb', 'Classifier::Bayes::PackedLayoutMath#packed_row_width',
      'packed_row_width', 'category_count'
    )
  end

  def test_packed_row_capacity_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/bayes/packed_layout_math.rb', 'Classifier::Bayes::PackedLayoutMath#packed_row_capacity',
      'packed_row_capacity', 'vocab_size * span'
    )
  end

  def test_packed_padding_count_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/bayes/packed_layout_math.rb', 'Classifier::Bayes::PackedLayoutMath#packed_padding_count',
      'packed_padding_count', '(width * span) - category_count - 1'
    )
  end

  def test_max_svd_rank_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/lsi/index_math.rb', 'Classifier::LSI::IndexMath#max_svd_rank', 'max_svd_rank', 'term_count'
    )
  end

  def test_positive_cutoff_count_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/lsi/index_math.rb', 'Classifier::LSI::IndexMath#positive_cutoff_count',
      'positive_cutoff_count', 'rounded_count'
    )
  end

  def test_bounded_cutoff_index_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/lsi/index_math.rb', 'Classifier::LSI::IndexMath#bounded_cutoff_index',
      'bounded_cutoff_index', 'kept_count - 1'
    )
  end

  def test_effective_vote_window_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/lsi/index_math.rb', 'Classifier::LSI::IndexMath#effective_vote_window',
      'effective_vote_window', 'rounded_window'
    )
  end

  def test_bounded_vote_limit_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/lsi/index_math.rb', 'Classifier::LSI::IndexMath#bounded_vote_limit',
      'bounded_vote_limit', 'candidate'
    )
  end

  def test_truncated_rank_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/lsi/index_math.rb', 'Classifier::LSI::IndexMath#truncated_rank', 'truncated_rank', 'current_rank'
    )
  end

  def test_neighbor_result_limit_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/knn/neighbor_math.rb', 'Classifier::KNN::NeighborMath#neighbor_result_limit',
      'neighbor_result_limit', 'k'
    )
  end

  def test_release_in_flight_count_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/knn/neighbor_math.rb', 'Classifier::KNN::NeighborMath#release_in_flight_count',
      'release_in_flight_count', 'current - 1'
    )
  end

  def test_positive_worker_count_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/parallel_batch/partition_math.rb', 'Classifier::ParallelBatch::PartitionMath#positive_worker_count',
      'positive_worker_count', 'processor_count'
    )
  end

  def test_clamped_default_workers_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/parallel_batch/partition_math.rb', 'Classifier::ParallelBatch::PartitionMath#clamped_default_workers',
      'clamped_default_workers', 'worker_count'
    )
  end

  def test_bounded_worker_count_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/parallel_batch/partition_math.rb', 'Classifier::ParallelBatch::PartitionMath#bounded_worker_count',
      'bounded_worker_count', 'requested_workers'
    )
  end

  def test_slice_end_index_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/parallel_batch/partition_math.rb', 'Classifier::ParallelBatch::PartitionMath#slice_end_index',
      'slice_end_index', 'offset + slice_size'
    )
  end

  def test_ngram_window_count_mutation_produces_counterexample
    assert_method_mutation_counterexample(
      'lib/classifier/tfidf/term_math.rb', 'Classifier::TFIDF::TermMath#ngram_window_count',
      'ngram_window_count', 'token_count - ngram_size + 1'
    )
  end

  private

  def verifier
    Trustmark::Verifier::Check.new
  end

  def read_source(relative_path)
    File.read(File.join(ROOT, relative_path))
  end

  def assert_method_mutation_counterexample(relative_path, expected_name, method_name, replacement_body)
    source = read_source(relative_path)
    pattern = /^( *)(def #{Regexp.escape(method_name)}\([^)]*\)[^\n]*\n).*?^\1end$/m
    mutant = source.sub(pattern) do
      indent = Regexp.last_match(1)
      "#{indent}#{Regexp.last_match(2)}#{indent}  #{replacement_body}\n#{indent}end"
    end

    refute_equal source, mutant, "mutation did not apply to #{relative_path}##{method_name}"
    result = verifier.source(mutant).find { |proof| proof.name == expected_name }

    refute_nil result, "missing proof result for #{expected_name}"
    assert_equal :counterexample, result.status, "#{expected_name} mutation was not rejected: #{result.detail}"
  end
end
