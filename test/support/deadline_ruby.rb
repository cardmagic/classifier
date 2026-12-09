require 'json'
require 'open3'
require 'rbconfig'

module DeadlineRuby
  DEADLINE_SECONDS = 5
  LIB_DIRECTORY = File.expand_path('../../lib', __dir__)

  Outcome = Data.define(:finished, :output, :errors)

  def run_ruby_with_deadline(code, *arguments)
    command = [RbConfig.ruby, '-I', LIB_DIRECTORY, '-e', code, *arguments]
    Open3.popen3({ 'SUPPRESS_LSI_WARNING' => 'true' }, *command) do |input, output, errors, waiter|
      input.close
      finished = !waiter.join(DEADLINE_SECONDS).nil?
      Process.kill(:KILL, waiter.pid) unless finished
      Outcome.new(finished:, output: output.read, errors: errors.read)
    end
  end

  def finished_report(outcome)
    assert outcome.finished, "The child Ruby process did not finish within #{DEADLINE_SECONDS} seconds"
    JSON.parse(outcome.output)
  rescue JSON::ParserError
    flunk "The child Ruby process gave no report: #{outcome.errors}"
  end
end
