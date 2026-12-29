require 'minitest/autorun'
require 'trustmark/verifier'

class TrustmarkDocumentCountProofTest < Minitest::Test
  def test_proof_reads_the_actual_production_source
    results = verifier.source(source)

    expected = %w[Classifier::Bayes#increment_document_count Classifier::Bayes#decrement_document_count
                  Classifier::Bayes#removable_word_count Classifier::Bayes#decrement_word_total
                  Classifier::Bayes#effective_vocab_size]

    assert_equal expected.sort, results.map(&:name).sort
    results.each { |result| assert_equal :proved, result.status, result.detail }
  end

  def test_historical_unconditional_decrement_has_zero_counterexample
    mutant = source.sub(/(    def decrement_document_count\(count\)\n).*?\n    end/m, "\\1      count - 1\n    end")

    refute_equal source, mutant
    # Restrict only the proof domain to historically valid nonnegative counts
    # to isolate the original bug, rather than negative legacy data.
    mutant = mutant.sub(/(    # A pure count transition called by untrain_single.*?      inputs count: Integer)/m,
                        "\\1\n      requires { |count| count >= 0 }")
    result = verifier.source(mutant).find { |proof| proof.name.end_with?('#decrement_document_count') }

    assert_equal :counterexample, result.status, result.detail
    assert_match(/\(a0 0\)/, result.detail)
  end

  def test_increment_mutation_is_rejected
    mutant = source.sub("def increment_document_count(count)\n      count + 1", "def increment_document_count(count)\n      count")

    refute_equal source, mutant
    result = verifier.source(mutant).find { |proof| proof.name.end_with?('#increment_document_count') }

    assert_equal :counterexample, result.status, result.detail
  end

  def test_unbounded_word_removal_is_rejected_for_valid_counts
    mutant = source.sub(/(    def removable_word_count\(original, requested\)\n).*?\n    end/m, "\\1      requested\n    end")

    refute_equal source, mutant
    # Focus on true over-untraining (the requested count exceeds the trained count).
    inputs = '      inputs original: Integer, requested: Integer'
    domain = '      requires { |original, requested| original >= 0 && requested > original }'
    mutant = mutant.sub(inputs, "#{inputs}\n#{domain}")
    result = verifier.source(mutant).find { |proof| proof.name.end_with?('#removable_word_count') }

    assert_equal :counterexample, result.status, result.detail
    assert_match(/a0/, result.detail)
    assert_match(/a1/, result.detail)
  end

  private

  def verifier
    Trustmark::Verifier::Check.new
  end

  def source
    File.read(File.expand_path('../../lib/classifier/bayes.rb', __dir__))
  end
end
