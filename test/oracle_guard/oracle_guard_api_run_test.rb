# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'stringio'

require_relative '../../script/oracle_guard'

class OracleGuardApiRunTest < Minitest::Test
  HEAD = 'abc123'
  BASE = 'def456'

  def test_workflow_edit_exits_one_without_an_override
    status, err = run_api(files: [file('.github/workflows/oracle-guard.yml', 'modified')], reviews: [])

    assert_equal 1, status
    assert_match(/protected oracle file was added, modified, or deleted/, err)
  end

  def test_owner_approved_override_on_the_head_exits_zero
    status, = run_api(
      files: [file('.github/workflows/oracle-guard.yml', 'modified')],
      reviews: [review('APPROVED', HEAD, 'OWNER', "oracle-override\n")]
    )

    assert_equal 0, status
  end

  def test_member_commented_override_on_the_head_exits_zero
    status, = run_api(
      files: [file('script/oracle_guard.rb', 'modified')],
      reviews: [review('COMMENTED', HEAD, 'MEMBER', "oracle-override\n")]
    )

    assert_equal 0, status
  end

  def test_override_on_the_wrong_commit_exits_one
    status, err = run_api(
      files: [file('Rakefile', 'modified')],
      reviews: [review('APPROVED', 'other', 'OWNER', "oracle-override\n")]
    )

    assert_equal 1, status
    assert_match(/protected oracle file was added, modified, or deleted/, err)
  end

  def test_later_changes_requested_revokes_the_override
    status, err = run_api(
      files: [file('Rakefile', 'modified')],
      reviews: [
        review('COMMENTED', HEAD, 'OWNER', "oracle-override\n", 'submitted_at' => '2027-01-01T10:00:00Z', 'id' => 1),
        review('CHANGES_REQUESTED', HEAD, 'MEMBER', "Please revise.\n", 'submitted_at' => '2027-01-01T11:00:00Z', 'id' => 2)
      ]
    )

    assert_equal 1, status
    assert_match(/protected oracle file was added, modified, or deleted/, err)
  end

  def test_protected_file_only_on_page_two_is_caught
    files = Array.new(100) { |index| file("doc#{index}.md", 'modified') } + [file('Rakefile', 'modified')]
    status, err = run_api(files: files, reviews: [])

    assert_equal 1, status
    assert_match(/protected oracle file was added, modified, or deleted/, err)
  end

  def test_head_sha_mismatch_fails_closed
    status, err = run_api(files: [file('README.md', 'modified')], reviews: [], head_sha: 'other')

    assert_equal 1, status
    assert_match(/head SHA/, err)
  end

  def test_missing_env_vars_fail_closed
    status, err = capture_run('ORACLE_GUARD_SOURCE' => 'api')

    assert_equal 1, status
    assert_match(/file list check failed/, err)
  end

  def test_network_error_fails_closed
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, **_kwargs| raise SocketError, 'getaddrinfo failed' }
    status, err = capture_run(api_env)

    assert_equal 1, status
    assert_match(/getaddrinfo failed/, err)
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  def test_non_hash_file_entry_fails_closed
    status, err = run_api(files: ['README.md'], reviews: [])

    assert_equal 1, status
    assert_match(/not an object/, err)
  end

  def file(filename, status, previous_filename: nil)
    entry = { 'filename' => filename, 'status' => status }
    entry['previous_filename'] = previous_filename if previous_filename
    entry
  end

  def review(state, commit_id, association, body, extra = {})
    {
      'state' => state,
      'commit_id' => commit_id,
      'author_association' => association,
      'body' => body
    }.merge(extra.transform_keys(&:to_s))
  end

  def api_env
    {
      'ORACLE_GUARD_SOURCE' => 'api',
      'ORACLE_GUARD_BASE' => BASE,
      'ORACLE_GUARD_HEAD' => HEAD,
      'GITHUB_REPOSITORY' => 'cardmagic/classifier',
      'GITHUB_TOKEN' => 'token',
      'ORACLE_GUARD_PR_NUMBER' => '1'
    }
  end

  def run_api(files:, reviews:, head_sha: HEAD)
    stub_github(files: files, reviews: reviews, head_sha: head_sha) { capture_run(api_env) }
  end

  def capture_run(env)
    stdout = $stdout
    stderr = $stderr
    captured = StringIO.new
    $stdout = StringIO.new
    $stderr = captured
    status = OracleGuard.run([], env, '/nonexistent-oracle-guard-root')
    [status, captured.string]
  ensure
    $stdout = stdout
    $stderr = stderr
  end

  def stub_github(files:, reviews:, head_sha:)
    original = Net::HTTP.method(:start)
    payload = {
      'head' => { 'sha' => head_sha },
      'base' => { 'ref' => 'master', 'sha' => BASE },
      'changed_files' => files.size
    }
    test = self
    Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs, &block|
      http = Object.new
      http.define_singleton_method(:request) do |request|
        test.response_for(request.path, payload, files, reviews)
      end
      block.call(http)
    end
    yield
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  def response_for(path, payload, files, reviews)
    if path.include?('/files')
      page = [path[/[?&]page=(\d+)/, 1].to_i, 1].max
      batch = files.slice((page - 1) * 100, 100) || []
      link = if (page * 100) < files.size
               %(<https://api.github.com/repos/cardmagic/classifier/pulls/1/files?per_page=100&page=#{page + 1}>; rel="next")
             end
      http_response(JSON.generate(batch), link)
    elsif path.include?('/reviews')
      http_response(JSON.generate(reviews))
    else
      http_response(JSON.generate(payload))
    end
  end

  def http_response(body, link = nil)
    response = Object.new
    response.define_singleton_method(:code) { '200' }
    response.define_singleton_method(:body) { body }
    response.define_singleton_method(:is_a?) { |klass| klass == Net::HTTPSuccess }
    response.define_singleton_method(:[]) { |key| key.to_s.downcase == 'link' ? link : nil }
    response
  end
end
