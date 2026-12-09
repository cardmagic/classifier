require_relative '../test_helper'
require_relative '../support/deadline_ruby'

class EmptyMatrixSvdTest < Minitest::Test
  include DeadlineRuby

  SVD_REPORT = <<~RUBY.freeze
    require 'classifier'
    rows = JSON.parse(ARGV.fetch(0))
    matrix = Classifier::LSI.backend == :native ? Classifier::Linalg::Matrix.alloc(rows) : Matrix.rows(rows)
    matrix = matrix.trans if ARGV[1] == 'transpose'
    u, v, singular_values = matrix.SV_decomp
    print JSON.generate(
      'backend' => Classifier::LSI.backend.to_s,
      'u' => [u.row_size, u.column_size],
      'v' => [v.row_size, v.column_size],
      'singular_values' => singular_values.to_a
    )
  RUBY

  def test_two_by_zero_matrix_returns_no_singular_values
    expected = { 'u' => [2, 0], 'v' => [0, 0], 'singular_values' => [] }

    assert_equal expected, svd_report([[], []])
  end

  def test_one_by_zero_matrix_returns_no_singular_values
    expected = { 'u' => [1, 0], 'v' => [0, 0], 'singular_values' => [] }

    assert_equal expected, svd_report([[]])
  end

  def test_zero_by_two_matrix_returns_no_singular_values
    expected = { 'u' => [2, 0], 'v' => [0, 0], 'singular_values' => [] }

    assert_equal expected, svd_report([[], []], 'transpose')
  end

  private

  def svd_report(rows, *)
    finished_report(run_ruby_with_deadline(SVD_REPORT, JSON.generate(rows), *))
  end
end
