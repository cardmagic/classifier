require_relative '../test_helper'

class LinalgSymmetricEigenTest < Minitest::Test
  SIZES = [2, 20, 21, 30, 40, 50, 64].freeze
  VALUES = [1.0, 0.1, 3.7, 1e-3].freeze

  def setup
    skip 'native extension not loaded' unless Classifier::LSI.backend == :native
  end

  # Many equal documents give a matrix of rank one. The rest of it is rounding
  # noise that gets smaller in each step, down to numbers that have no finite
  # reciprocal.
  def test_equal_rows_have_one_eigenvalue
    SIZES.product(VALUES) do |size, value|
      eigenvalues, eigenvectors = matrix.alloc(*Array.new(size) { Array.new(size, value) }).symmetric_eigen

      assert_in_delta size * value, eigenvalues.first, size * value * 1e-12
      eigenvalues.drop(1).each { |other| assert_in_delta 0.0, other, size * value * 1e-12 }
      eigenvectors.to_a.first.each { |entry| assert_in_delta 1 / Math.sqrt(size), entry.abs, 1e-12 }
    end
  end

  def test_a_small_separate_block_keeps_its_eigenvalues
    rows = [[1e-32, 1e-32, 0.0], [1e-32, 1e-32, 0.0], [0.0, 0.0, 1.0]]
    eigenvalues, = matrix.alloc(*rows).symmetric_eigen

    assert_in_delta 1.0, eigenvalues[0], 1e-12
    assert_in_delta 2e-32, eigenvalues[1], 1e-44
    assert_in_delta 0.0, eigenvalues[2], 1e-44
  end

  def test_an_index_of_equal_documents_can_be_built
    lsi = Classifier::LSI.new(auto_rebuild: false)
    50.times { |number| lsi.add_item("ruby gem number #{number}", 'Ruby') }

    lsi.build_index

    assert_equal 'Ruby', lsi.classify('ruby gem')
  end

  private

  def matrix
    Classifier::Linalg::Matrix
  end
end
