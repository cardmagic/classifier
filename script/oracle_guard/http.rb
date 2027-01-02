# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'

module OracleGuard
  HTTP_OPEN_TIMEOUT = 10
  HTTP_READ_TIMEOUT = 10
  REPOSITORY_SEGMENT = /\A[A-Za-z0-9_.-]+\z/
  PR_NUMBER_FORMAT = /\A[1-9][0-9]*\z/

  class ApiError < StandardError; end

  module_function

  def validate_github_ids!(repository, token, pr_number, error_class)
    raise error_class, 'GitHub API check needs GITHUB_REPOSITORY, GITHUB_TOKEN, and the pull request number' if
      [repository, token, pr_number].any? { |value| value.to_s.empty? }
    raise error_class, "unexpected repository #{repository.inspect}" unless valid_repository?(repository)
    raise error_class, "unexpected pull request number #{pr_number.inspect}" unless pr_number.to_s.match?(PR_NUMBER_FORMAT)
  end

  def valid_repository?(repository)
    owner, repo, extra = repository.to_s.split('/', 3)
    return false if extra || owner.to_s.empty? || repo.to_s.empty?
    return false if [owner, repo].intersect?(['.', '..'])

    owner.match?(REPOSITORY_SEGMENT) && repo.match?(REPOSITORY_SEGMENT)
  end

  def github_get(path, token)
    uri = github_uri(path)
    request = Net::HTTP::Get.new(uri)
    request['Accept'] = 'application/vnd.github+json'
    request['User-Agent'] = 'classifier-oracle-guard'
    request['Authorization'] = "Bearer #{token}" unless token.to_s.empty?
    response = Net::HTTP.start(
      uri.hostname, uri.port,
      use_ssl: true,
      open_timeout: HTTP_OPEN_TIMEOUT,
      read_timeout: HTTP_READ_TIMEOUT
    ) { |http| http.request(request) }
    raise ApiError, "GitHub API #{path} failed with HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    response
  rescue ApiError
    raise
  rescue StandardError => e
    raise ApiError, "GitHub API #{path} failed: #{e.message}"
  end

  def github_json_response(path, token)
    response = github_get(path, token)
    body = response.body
    raise ApiError, "GitHub API #{path} returned an empty body" if body.nil? || body.empty?

    [JSON.parse(body), response]
  rescue JSON::ParserError => e
    raise ApiError, "GitHub API #{path} returned invalid JSON: #{e.message}"
  end

  def github_uri(path)
    uri = path.start_with?('https://') ? URI(path) : URI("https://api.github.com#{path}")
    raise ApiError, "unexpected GitHub API URL #{path}" unless
      uri.scheme == 'https' && uri.hostname == 'api.github.com' && uri.port == 443

    uri
  end

  def github_next_link(response)
    header = response.respond_to?(:[]) ? response['link'].to_s : ''
    return nil if header.empty?

    header.split(',').each do |part|
      url, *params = part.split(';').map(&:strip)
      next unless params.include?('rel="next"')

      match = url.match(/\A<(.+)>\z/)
      raise ApiError, 'GitHub API returned an unexpected Link header' unless match

      return match[1]
    end
    nil
  end
end
