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

  def test_child_that_exits_after_the_deadline_but_before_the_kill_is_unfinished
    outcome = run_ruby_with_deadline('sleep 0.2', deadline: 0.01)

    refute outcome.finished
  end

  private

  def kill_child(waiter)
    waiter.join
    super
  end
end
