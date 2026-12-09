require 'json'
require 'open3'
require 'rbconfig'

module DeadlineRuby
  DEADLINE_SECONDS = 5
  LIB_DIRECTORY = File.expand_path('../../lib', __dir__)

  Outcome = Data.define(:finished, :output, :errors)

  def run_ruby_with_deadline(code, *arguments, deadline: DEADLINE_SECONDS)
    command = [RbConfig.ruby, '-I', LIB_DIRECTORY, '-e', code, *arguments]
    Open3.popen3({ 'SUPPRESS_LSI_WARNING' => 'true' }, *command) do |input, output, errors, waiter|
      input.close
      output_reader = Thread.new { output.read }
      errors_reader = Thread.new { errors.read }
      finished = !waiter.join(deadline).nil?
      kill_child(waiter) unless finished
      Outcome.new(finished:, output: output_reader.value, errors: errors_reader.value)
    end
  end

  def kill_child(waiter)
    Process.kill(:KILL, waiter.pid)
  rescue Errno::ESRCH
    nil
  end

  def finished_report(outcome)
    assert outcome.finished, "The child Ruby process did not finish within #{DEADLINE_SECONDS} seconds"
    report = parse_report(outcome)

    assert_equal Classifier::LSI.backend.to_s, report.delete('backend'), 'The child Ruby process used a different LSI backend'
    report
  end

  def parse_report(outcome)
    JSON.parse(outcome.output)
  rescue JSON::ParserError
    flunk "The child Ruby process gave no report: #{outcome.errors}"
  end
end
