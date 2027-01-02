# frozen_string_literal: true

require 'minitest/autorun'

require_relative '../../script/oracle_guard'

class OracleGuardHttpTest < Minitest::Test
  def test_validate_github_ids_accepts_a_normal_repository_and_number
    OracleGuard.validate_github_ids!('cardmagic/classifier', 'token', '1', OracleGuard::ApiError)
  end

  def test_validate_github_ids_rejects_dot_segments_and_bad_numbers
    ['./classifier', 'cardmagic/.', 'cardmagic/..', '../classifier', 'cardmagic/classifier/extra'].each do |repository|
      error = assert_raises(OracleGuard::ApiError) do
        OracleGuard.validate_github_ids!(repository, 'token', '1', OracleGuard::ApiError)
      end

      assert_match(/repository/, error.message)
    end

    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.validate_github_ids!('cardmagic/classifier', 'token', '0', OracleGuard::ApiError)
    end

    assert_match(/pull request number/, error.message)
  end

  def test_github_uri_rejects_a_non_api_host
    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.github_uri('https://example.com/repos/cardmagic/classifier/pulls/1')
    end

    assert_match(/unexpected GitHub API URL/, error.message)
  end

  def test_github_uri_rejects_http_and_a_non_443_port
    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.github_uri('http://api.github.com/repos/cardmagic/classifier/pulls/1')
    end

    assert_match(/unexpected GitHub API URL/, error.message)

    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.github_uri('https://api.github.com:444/repos/cardmagic/classifier/pulls/1')
    end

    assert_match(/unexpected GitHub API URL/, error.message)
  end

  def test_malformed_link_header_fails_closed
    response = Object.new
    response.define_singleton_method(:[]) { |_key| 'https://api.github.com/next; rel="next"' }

    error = assert_raises(OracleGuard::ApiError) { OracleGuard.github_next_link(response) }

    assert_match(/Link header/, error.message)
  end

  def test_link_header_parses_rfc8288_rel_forms
    {
      '<https://api.github.com/next>; rel="next"' => 'https://api.github.com/next',
      '<https://api.github.com/next>; REL=next' => 'https://api.github.com/next',
      '<https://api.github.com/next>; rel = next' => 'https://api.github.com/next',
      '<https://api.github.com/next>; rel="prev next"' => 'https://api.github.com/next',
      '<https://api.github.com/prev>; rel="prev", <https://api.github.com/next>; rel=next' =>
        'https://api.github.com/next'
    }.each do |header, expected|
      response = Object.new
      response.define_singleton_method(:[]) { |_key| header }

      assert_equal expected, OracleGuard.github_next_link(response)
    end
  end

  def test_github_uri_wraps_invalid_uri_as_api_error
    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.github_uri('https://[')
    end

    assert_match(/invalid/, error.message)
  end

  def test_multiple_rel_next_links_fail_closed
    response = Object.new
    response.define_singleton_method(:[]) do |_key|
      '<https://api.github.com/a>; rel=next, <https://api.github.com/b>; rel=next'
    end

    error = assert_raises(OracleGuard::ApiError) { OracleGuard.github_next_link(response) }

    assert_match(/rel=next/, error.message)
  end

  def test_trailing_empty_link_param_fails_closed
    response = Object.new
    response.define_singleton_method(:[]) { |_key| '<https://api.github.com/next>; rel=next;' }

    error = assert_raises(OracleGuard::ApiError) { OracleGuard.github_next_link(response) }

    assert_match(/Link header/, error.message)
  end

  def test_github_uri_rejects_userinfo
    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.github_uri('https://user@api.github.com/repos/cardmagic/classifier/pulls/1')
    end

    assert_match(/unexpected GitHub API URL/, error.message)
  end

  def test_github_uri_treats_only_slash_paths_as_relative
    uri = OracleGuard.github_uri('/repos/cardmagic/classifier/pulls/1')

    assert_equal 'https', uri.scheme
    assert_equal 'api.github.com', uri.hostname
    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.github_uri('repos/cardmagic/classifier/pulls/1')
    end

    assert_match(/unexpected GitHub API URL/, error.message)
  end

  def test_empty_body_fails_closed
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs|
      response = Object.new
      response.define_singleton_method(:code) { '204' }
      response.define_singleton_method(:body) { '' }
      response.define_singleton_method(:is_a?) { |klass| klass == Net::HTTPSuccess }
      response
    end

    error = assert_raises(OracleGuard::ApiError) do
      OracleGuard.github_json_response('/repos/cardmagic/classifier/pulls/1', 'token')
    end

    assert_match(/empty body/, error.message)
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end
end
