# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'open3'
require 'stringio'

require_relative '../../script/oracle_guard'

class OracleGuardFilesTest < Minitest::Test
  STATUSES = %w[added removed modified renamed copied changed unchanged].freeze
  HEAD = 'abc123'
  BASE = 'def456'

  STATUSES.each do |status|
    define_method("test_#{status}_protected_filename_fails") do
      entry = status == 'renamed' ? file('Rakefile', status, previous_filename: 'notes.txt') : file('Rakefile', status)
      findings = OracleGuard.findings_from_pull_files([entry])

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

  def test_fetch_reads_the_second_page_from_the_link_header
    files = Array.new(100) { |index| file("doc#{index}.md", 'modified') } + [file('README.md', 'modified')]
    stub_github(files: files) do
      collected = fetch_files

      assert_equal 101, collected.size
      assert_empty OracleGuard.findings_from_pull_files(collected)
    end
  end

  def test_fetch_allows_a_short_page_that_still_has_rel_next
    files = [file('README.md', 'modified'), file('notes.txt', 'modified')]
    stub_github(files: files, short_page_with_next: true) do
      collected = fetch_files

      assert_equal 2, collected.size
    end
  end

  def test_fetch_fails_closed_when_an_empty_page_still_has_rel_next
    stub_github(files: [], force_next_on_empty_page: true, changed_files: 0) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/empty page/, error.message)
    end
  end

  def test_fetch_fails_closed_when_a_next_url_repeats
    stub_github(files: Array.new(100) { |index| file("doc#{index}.md", 'modified') }, repeat_next: true) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/repeated next URL/, error.message)
    end
  end

  def test_fetch_fails_closed_at_the_3000_file_cap
    stub_github(files: [file('README.md', 'modified')], changed_files: 3000) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/3000 changed files/, error.message)
    end
  end

  def test_fetch_fails_closed_when_pagination_collects_3000_files
    files = Array.new(OracleGuard::FILE_LIST_LIMIT) { |index| file("doc#{index}.md", 'modified') }
    stub_github(files: files, changed_files: OracleGuard::FILE_LIST_LIMIT - 1) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/returned 3000 files/, error.message)
    end
  end

  def test_fetch_fails_closed_when_collected_count_differs_from_changed_files
    stub_github(files: [file('README.md', 'modified')], changed_files: 2) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/collected/, error.message)
    end
  end

  def test_fetch_fails_closed_on_head_sha_mismatch
    stub_github(files: [file('README.md', 'modified')], head_sha: 'other') do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/head SHA/, error.message)
    end
  end

  def test_fetch_allows_a_base_sha_that_moved_away_from_the_checked_out_commit
    stub_github(files: [file('README.md', 'modified')], base_sha: 'movedbase') do
      collected = fetch_files

      assert_equal 1, collected.size
    end
  end

  def test_fetch_fails_closed_when_the_after_read_changes_head
    stub_github(
      files: [file('README.md', 'modified')],
      after: pull_payload(head_sha: 'other', files: [file('README.md', 'modified')])
    ) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/head SHA/, error.message)
    end
  end

  def test_fetch_fails_closed_when_the_after_read_changes_base_sha
    stub_github(
      files: [file('README.md', 'modified')],
      after: pull_payload(base_sha: 'otherbase', files: [file('README.md', 'modified')])
    ) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/base SHA changed/, error.message)
    end
  end

  def test_fetch_fails_closed_when_the_after_read_leaves_master
    stub_github(
      files: [file('README.md', 'modified')],
      after: pull_payload(base_ref: 'release', files: [file('README.md', 'modified')])
    ) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/not master/, error.message)
    end
  end

  def test_fetch_fails_closed_when_changed_files_changes_between_reads
    stub_github(
      files: [file('README.md', 'modified')],
      after: pull_payload(changed_files: 2, files: [file('README.md', 'modified')])
    ) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/changed_files/, error.message)
    end
  end

  def test_fetch_fails_closed_on_duplicate_filenames_across_pages
    files = Array.new(100) { |index| file("doc#{index}.md", 'modified') } + [file('doc0.md', 'modified')]
    stub_github(files: files) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/duplicate filename/, error.message)
    end
  end

  def test_fetch_fails_closed_on_api_error
    with_http_response('403', 'nope') do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/HTTP 403/, error.message)
    end
  end

  def test_fetch_fails_closed_on_invalid_json
    with_http_response('200', 'not-json') do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/invalid JSON/, error.message)
    end
  end

  def test_fetch_fails_closed_on_non_array_file_response
    stub_github(files: { 'no' => 'list' }) do
      error = assert_raises(OracleGuard::FilesError) { fetch_files }

      assert_match(/non-list/, error.message)
    end
  end

  def test_findings_fail_closed_on_unexpected_file_shape
    error = assert_raises(OracleGuard::FilesError) do
      OracleGuard.findings_from_pull_files([{ 'status' => 'modified' }])
    end

    assert_match(/filename/, error.message)
  end

  def test_findings_fail_closed_on_non_string_filename
    error = assert_raises(OracleGuard::FilesError) do
      OracleGuard.findings_from_pull_files([{ 'filename' => 1, 'status' => 'modified' }])
    end

    assert_match(/filename/, error.message)
  end

  def test_findings_fail_closed_on_unexpected_status
    error = assert_raises(OracleGuard::FilesError) do
      OracleGuard.findings_from_pull_files([file('README.md', 'exploded')])
    end

    assert_match(/status/, error.message)
  end

  def test_findings_fail_closed_when_renamed_lacks_previous_filename
    error = assert_raises(OracleGuard::FilesError) do
      OracleGuard.findings_from_pull_files([file('notes.txt', 'renamed')])
    end

    assert_match(/previous_filename/, error.message)
  end

  def test_findings_fail_closed_on_non_hash_entry
    error = assert_raises(OracleGuard::FilesError) do
      OracleGuard.findings_from_pull_files(['README.md'])
    end

    assert_match(/not an object/, error.message)
  end

  def test_api_run_does_not_read_the_working_tree
    original_tree = OracleGuard.method(:load_git_tree)
    OracleGuard.define_singleton_method(:load_git_tree) { |*_args| raise 'working tree read' }
    stub_github(files: [file('README.md', 'modified')]) do
      status = capture_run(api_env)

      assert_equal 0, status
    end
  ensure
    OracleGuard.define_singleton_method(:load_git_tree, original_tree)
  end

  def test_unexpected_source_fails_closed
    status = capture_run(api_env.merge('ORACLE_GUARD_SOURCE' => 'working-tree'))

    assert_equal 1, status
  end

  def test_pull_helper_loads_without_files_rb
    output, status = Open3.capture2e(
      'ruby', '-w', '-e',
      'require_relative "script/oracle_guard/pull"; print OracleGuard::FILE_LIST_LIMIT',
      chdir: File.expand_path('../..', __dir__)
    )

    assert_predicate status, :success?, output
    assert_equal '3000', output
  end

  def file(filename, status, previous_filename: nil)
    entry = { 'filename' => filename, 'status' => status }
    entry['previous_filename'] = previous_filename if previous_filename
    entry
  end

  def fetch_files
    OracleGuard.fetch_pull_files(
      repository: 'cardmagic/classifier', token: 'token', pr_number: '1',
      head_sha: HEAD
    )
  end

  def api_env
    {
      'ORACLE_GUARD_SOURCE' => 'api',
      'ORACLE_GUARD_HEAD' => HEAD,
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

  def pull_payload(head_sha: HEAD, base_sha: BASE, base_ref: 'master', changed_files: nil, files: [])
    {
      'head' => { 'sha' => head_sha },
      'base' => { 'ref' => base_ref, 'sha' => base_sha },
      'changed_files' => changed_files.nil? ? Array(files).size : changed_files
    }
  end

  def stub_github(files:, **options)
    original = Net::HTTP.method(:start)
    before = pull_payload(
      head_sha: options.fetch(:head_sha, HEAD),
      base_sha: options.fetch(:base_sha, BASE),
      changed_files: options[:changed_files],
      files: files
    )
    reads = { count: 0 }
    test = self
    Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs, &block|
      http = Object.new
      http.define_singleton_method(:request) do |request|
        payload = before
        unless request.path.include?('/files')
          reads[:count] += 1
          payload = options[:after] if options[:after] && reads[:count] > 1
        end
        test.response_for(request.path, payload, files, options)
      end
      block.call(http)
    end
    yield
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  def response_for(path, payload, files, options)
    return http_response('200', JSON.generate(payload)) unless path.include?('/files')

    page = path[/[?&]page=(\d+)/, 1].to_i
    page = 1 if page.zero?
    page_size = options[:short_page_with_next] ? 1 : 100
    batch = files.is_a?(Array) ? (files.slice((page - 1) * page_size, page_size) || []) : files
    http_response('200', JSON.generate(batch), file_link(files, page, page_size, options))
  end

  def file_link(files, page, page_size, options)
    first = 'https://api.github.com/repos/cardmagic/classifier/pulls/1/files?per_page=100'
    return %(<#{first}>; rel="next") if options[:repeat_next]
    return %(<#{first}&page=2>; rel="next") if options[:force_next_on_empty_page]
    return unless files.is_a?(Array) && (page * page_size) < files.size

    %(<#{first}&page=#{page + 1}>; rel="next")
  end

  def http_response(code, body, link = nil)
    response = Object.new
    response.define_singleton_method(:code) { code }
    response.define_singleton_method(:body) { body }
    response.define_singleton_method(:is_a?) { |klass| klass == Net::HTTPSuccess && code == '200' }
    response.define_singleton_method(:[]) { |key| key.to_s.downcase == 'link' ? link : nil }
    response
  end

  def with_http_response(code, body)
    original = Net::HTTP.method(:start)
    test = self
    Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs|
      test.http_response(code, body)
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
