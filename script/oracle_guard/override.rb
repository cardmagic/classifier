# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'

module OracleGuard
  OVERRIDE_ASSOCIATIONS = %w[OWNER MEMBER].freeze
  OVERRIDE_STATES = %w[APPROVED COMMENTED].freeze
  OVERRIDE_MARKER = 'oracle-override'

  class OverrideError < StandardError; end

  module_function

  def override_allowed?(reviews, head_sha)
    Array(reviews).any? { |review| override_review?(review, head_sha) }
  end

  def override_review?(review, head_sha)
    review.is_a?(Hash) &&
      OVERRIDE_STATES.include?(review['state'].to_s) &&
      review['commit_id'] == head_sha &&
      OVERRIDE_ASSOCIATIONS.include?(review['author_association'].to_s) &&
      override_marker?(review['body'])
  end

  def override_marker?(body)
    body.to_s.each_line.any? { |line| line.chomp == OVERRIDE_MARKER }
  end

  def fetch_reviews(repository:, token:, pr_number:)
    raise OverrideError, 'override check needs GITHUB_REPOSITORY, GITHUB_TOKEN, and the pull request number' if
      [repository, token, pr_number].any? { |value| value.to_s.empty? }

    github_paginated("/repos/#{repository}/pulls/#{pr_number}/reviews", token)
  end

  def github_paginated(path, token)
    items = []
    page = 1
    loop do
      batch = github_json("#{path}?per_page=100&page=#{page}", token)
      raise OverrideError, "GitHub API returned a non-list for #{path}" unless batch.is_a?(Array)

      items.concat(batch)
      break if batch.size < 100

      page += 1
    end
    items
  end

  def github_json(path, token)
    uri = URI("https://api.github.com#{path}")
    request = Net::HTTP::Get.new(uri)
    request['Accept'] = 'application/vnd.github+json'
    request['User-Agent'] = 'classifier-oracle-guard'
    request['Authorization'] = "Bearer #{token}" unless token.to_s.empty?
    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) { |http| http.request(request) }
    raise OverrideError, "GitHub API #{path} failed with HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)
  rescue JSON::ParserError => e
    raise OverrideError, "GitHub API #{path} returned invalid JSON: #{e.message}"
  rescue OverrideError
    raise
  rescue StandardError => e
    raise OverrideError, "GitHub API #{path} failed: #{e.message}"
  end
end
