require_relative '../test_helper'
require_relative 'deadline_ruby'

class DeadlineRubyTest < Minitest::Test
  include DeadlineRuby

  def test_large_child_output_does_not_block_the_child
    outcome = run_ruby_with_deadline("$stderr.write('~' * 1_000_000); $stdout.write('~' * 1_000_000)")

    assert outcome.finished
    assert_equal '~' * 1_000_000, outcome.output
    assert_equal 1_000_000, outcome.errors.count('~')
  end
end
