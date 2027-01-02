# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'stringio'

require_relative '../../script/oracle_guard'

class OracleGuardFilesTest < Minitest::Test
  STATUSES = %w[added removed modified renamed copied changed unchanged].freeze

  STATUSES.each do |status|
    define_method("test_#{status}_protected_filename_fails") do
      findings = OracleGuard.findings_from_pull_files([file('Rakefile', status)])

      assert_finding findings, 'Rakefile', /#{status}/
    end
  end

  def test_unrelated_file_passes
    findings = OracleGuard.findings_from_pull_files([file('README.md', 'modified')])

    assert_empty findings
  end

  def test_rename_fails_when_new_name_is_protected
    findings = OracleGuard.findings_from_pull_files(
      [file('Rakefile', 'renamed', previous_filename: 'notes.txt')]
    )

    assert_finding findings, 'Rakefile', /renamed/
  end

  def test_rename_fails_when_previous_name_is_protected
    findings = OracleGuard.findings_from_pull_files(
      [file('notes.txt', 'renamed', previous_filename: 'Rakefile')]
    )

    assert_finding findings, 'Rakefile', /renamed/
  end

  def test_rename_fails_when_either_side_is_a_protected_directory
    findings = OracleGuard.findings_from_pull_files(
      [file('docs/moved.rb', 'renamed', previous_filename: 'test/property/sample_property_test.rb')]
    )

    assert_finding findings, 'test/property/sample_property_test.rb', /renamed/
  end

  def test_directory_name_itself_is_protected
    findings = OracleGuard.findings_from_pull_files([file('rakelib', 'added')])

    assert_finding findings, 'rakelib', /added/
  end

  def test_workflow_edit_is_protected_without_reading_contents
    findings = OracleGuard.findings_from_pull_files(
      [file('.github/workflows/oracle-guard.yml', 'modified')]
    )

    assert_finding findings, '.github/workflows/oracle-guard.yml', /modified/
  end

  def test_fetch_reads_the_second_page
    pages = {
      '1' => Array.new(100) { |index| file("doc#{index}.md", 'modified') },
      '2' => [file('README.md', 'modified')]
    }
    stub_file_pages(pages) do
      files = OracleGuard.fetch_pull_files(repository: 'cardmagic/classifier', token: 'token', pr_number: '1')

      assert_equal 101, files.size
      assert_empty OracleGuard.findings_from_pull_files(files)
    end
  end

  def test_fetch_fails_closed_at_the_3000_file_cap
    pages = {}
    30.times do |page|
      pages[(page + 1).to_s] = Array.new(100) { |index| file("doc#{page}-#{index}.md", 'modified') }
    end
    stub_file_pages(pages) do
      error = assert_raises(OracleGuard::FilesError) do
        OracleGuard.fetch_pull_files(repository: 'cardmagic/classifier', token: 'token', pr_number: '1')
      end

      assert_match(/3000/, error.message)
    end
  end

  def test_fetch_fails_closed_on_api_error
    with_http_response('403', 'nope') do
      error = assert_raises(OracleGuard::FilesError) do
        OracleGuard.fetch_pull_files(repository: 'cardmagic/classifier', token: 'token', pr_number: '1')
      end

      assert_match(/HTTP 403/, error.message)
    end
  end

  def test_fetch_fails_closed_on_invalid_json
    with_http_response('200', 'not-json') do
      error = assert_raises(OracleGuard::FilesError) do
        OracleGuard.fetch_pull_files(repository: 'cardmagic/classifier', token: 'token', pr_number: '1')
      end

      assert_match(/invalid JSON/, error.message)
    end
  end

  def test_fetch_fails_closed_on_non_array_response
    with_http_response('200', '{}') do
      error = assert_raises(OracleGuard::FilesError) do
        OracleGuard.fetch_pull_files(repository: 'cardmagic/classifier', token: 'token', pr_number: '1')
      end

      assert_match(/non-list/, error.message)
    end
  end

  def test_findings_fail_closed_on_unexpected_file_shape
    error = assert_raises(OracleGuard::FilesError) do
      OracleGuard.findings_from_pull_files([{ 'status' => 'modified' }])
    end

    assert_match(/filename/, error.message)
  end

  def test_findings_fail_closed_on_unexpected_status
    error = assert_raises(OracleGuard::FilesError) do
      OracleGuard.findings_from_pull_files([file('README.md', 'exploded')])
    end

    assert_match(/status/, error.message)
  end

  def test_api_run_does_not_read_the_working_tree
    files = [file('README.md', 'modified')]
    original_fetch = OracleGuard.method(:fetch_pull_files)
    original_tree = OracleGuard.method(:load_git_tree)
    OracleGuard.define_singleton_method(:fetch_pull_files) { |**_| files }
    OracleGuard.define_singleton_method(:load_git_tree) { |*_args| raise 'working tree read' }

    status = capture_run(api_env)

    assert_equal 0, status
  ensure
    OracleGuard.define_singleton_method(:fetch_pull_files, original_fetch)
    OracleGuard.define_singleton_method(:load_git_tree, original_tree)
  end

  def test_api_run_fails_closed_when_the_file_list_cannot_be_read
    original = OracleGuard.method(:fetch_pull_files)
    OracleGuard.define_singleton_method(:fetch_pull_files) { |**_| raise OracleGuard::FilesError, 'boom' }

    status = capture_run(api_env)

    assert_equal 1, status
  ensure
    OracleGuard.define_singleton_method(:fetch_pull_files, original)
  end

  private

  def file(filename, status, previous_filename: nil)
    entry = { 'filename' => filename, 'status' => status }
    entry['previous_filename'] = previous_filename if previous_filename
    entry
  end

  def api_env
    {
      'ORACLE_GUARD_SOURCE' => 'api',
      'ORACLE_GUARD_HEAD' => 'abc123',
      'GITHUB_REPOSITORY' => 'cardmagic/classifier',
      'GITHUB_TOKEN' => 'token',
      'ORACLE_GUARD_PR_NUMBER' => '1'
    }
  end

  def capture_run(env)
    stdout = $stdout
    stderr = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    OracleGuard.run([], env, '/nonexistent-oracle-guard-root')
  ensure
    $stdout = stdout
    $stderr = stderr
  end

  def stub_file_pages(pages)
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs, &block|
      http = Object.new
      http.define_singleton_method(:request) do |request|
        page = request.path[/[?&]page=(\d+)/, 1]
        response = Object.new
        body = JSON.generate(pages.fetch(page))
        response.define_singleton_method(:code) { '200' }
        response.define_singleton_method(:body) { body }
        response.define_singleton_method(:is_a?) { |klass| klass == Net::HTTPSuccess }
        response
      end
      block.call(http)
    end
    yield
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  def with_http_response(code, body)
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs|
      response = Object.new
      response.define_singleton_method(:code) { code }
      response.define_singleton_method(:body) { body }
      response.define_singleton_method(:is_a?) { |klass| klass == Net::HTTPSuccess && code == '200' }
      response
    end
    yield
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  def assert_finding(findings, path, pattern)
    match = findings.find { |finding| finding.path == path && finding.message.match?(pattern) }

    assert match, "expected #{path} #{pattern.inspect} in:\n#{findings.join("\n")}"
  end
end
