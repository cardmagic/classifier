require 'classifier'
require 'rbconfig/sizeof'

# Runs one failing native call many times and prints by how many kilobytes the
# resident memory grew for each round. memory_release_test.rb starts it in a new
# process, because memory that other tests released would change the result.
#
#   ruby -Ilib test/linalg/memory_growth.rb vector_alloc_with_a_string
module MemoryGrowth
  PROC_STATUS = '/proc/self/status'.freeze
  NUMBERS = Array.new(2000, 1.0).freeze
  NUMBERS_THEN_STRING = (NUMBERS + ['x']).freeze
  OVERFLOWING_SIZE = 2**((RbConfig::SIZEOF['size_t'] * 8) - 2)
  CALLS = Hash.new(20_000).merge('vector_alloc_with_an_overflowing_size' => 200_000).freeze
  WARM_UP_ROUNDS = 2
  MEASURED_ROUNDS = 3
  VECTOR = Classifier::Linalg::Vector
  MATRIX = Classifier::Linalg::Matrix

  module_function

  def operations
    numbers = VECTOR.alloc(NUMBERS)
    basis = MATRIX.zeros(200, 4)
    inputs = Array.new(20, VECTOR.alloc(NUMBERS.first(200))) + [VECTOR.alloc(NUMBERS.first(199))]
    {
      'vector_alloc_with_a_string' => -> { expect_error(TypeError) { VECTOR.alloc(NUMBERS_THEN_STRING) } },
      'matrix_alloc_with_a_string' => -> { expect_error(TypeError) { MATRIX.alloc([NUMBERS_THEN_STRING]) } },
      'matrix_diag_with_a_string' => -> { expect_error(TypeError) { MATRIX.diag(NUMBERS_THEN_STRING) } },
      'collect_with_break' => -> { numbers.collect { |value| break if value.positive? } },
      'collect_with_a_string_result' => -> { expect_error(TypeError) { numbers.collect { 'x' } } },
      'batch_project_with_a_wrong_size_vector' => -> { expect_error(ArgumentError) { basis.batch_project(inputs) } },
      'vector_alloc_with_an_overflowing_size' => -> { expect_error(ArgumentError) { VECTOR.alloc(OVERFLOWING_SIZE) } }
    }
  end

  def expect_error(error_class)
    yield
  rescue error_class
    nil
  else
    raise "expected #{error_class}"
  end

  def kilobytes_per_round(name)
    operation = operations.fetch(name)
    calls = CALLS[name]
    (WARM_UP_ROUNDS * calls).times { operation.call }
    before = resident_kilobytes
    (MEASURED_ROUNDS * calls).times { operation.call }
    (resident_kilobytes - before) / MEASURED_ROUNDS
  end

  def resident_kilobytes
    GC.start
    Integer(File.read(PROC_STATUS)[/^VmRSS:\s+(\d+)/, 1])
  end
end

puts MemoryGrowth.kilobytes_per_round(ARGV.fetch(0)) if $PROGRAM_NAME == __FILE__
