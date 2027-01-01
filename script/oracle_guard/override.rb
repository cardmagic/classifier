# frozen_string_literal: true

require 'json'
require 'net/http'
require 'time'
require 'uri'

module OracleGuard
  OVERRIDE_LABEL = 'oracle-override'
  MAINTAINER_PERMISSIONS = %w[admin maintain].freeze

  class OverrideError < StandardError; end

  module_function

  def override_allowed?(context)
    return false unless Array(context[:labels]).map(&:to_s).include?(OVERRIDE_LABEL)
    return false if context[:labeled_by].to_s.empty?
    return false unless maintainer_role?(context[:permission]) || maintainer_role?(context[:role_name])
    return true if confirmed_current_head?(context)
    return false if context[:labeled_at].nil? || context[:head_changed_at].nil?

    context[:labeled_at] > context[:head_changed_at]
  end

  def confirmed_current_head?(context)
    head_sha = context[:head_sha].to_s
    !head_sha.empty? && context[:confirmed_sha].to_s == head_sha
  end

  def maintainer_role?(value)
    MAINTAINER_PERMISSIONS.include?(value.to_s)
  end

  def fetch_override_context(repository:, token:, pr_number:, head_sha:)
    raise OverrideError, 'override check needs GITHUB_REPOSITORY, GITHUB_TOKEN, and the pull request number' if
      [repository, token, pr_number, head_sha].any? { |value| value.to_s.empty? }

    labels = github_json("/repos/#{repository}/issues/#{pr_number}/labels", token).map { |label| label['name'] }
    events = github_paginated("/repos/#{repository}/issues/#{pr_number}/events", token)
    labeled = events.reverse.find { |event| event['event'] == 'labeled' && event.dig('label', 'name') == OVERRIDE_LABEL }
    actor = labeled&.dig('actor', 'login')
    access = collaborator_access(repository, actor, token)
    commit = github_json("/repos/#{repository}/commits/#{head_sha}", token)
    comments = github_paginated("/repos/#{repository}/issues/#{pr_number}/comments", token)
    {
      labels: labels,
      labeled_by: actor,
      permission: access[:permission],
      role_name: access[:role_name],
      labeled_at: parse_time(labeled && labeled['created_at']),
      head_changed_at: parse_time(commit.dig('commit', 'committer', 'date')),
      head_sha: head_sha,
      confirmed_sha: confirming_sha(comments, repository, token, head_sha, commit)
    }
  end

  def confirming_sha(comments, repository, token, head_sha, commit)
    head_changed_at = parse_time(commit.dig('commit', 'committer', 'date'))
    comments.reverse_each do |comment|
      next unless comment['body'].to_s.include?(head_sha)
      next if head_changed_at && parse_time(comment['created_at']) <= head_changed_at

      access = collaborator_access(repository, comment.dig('user', 'login'), token)
      return head_sha if maintainer_role?(access[:permission]) || maintainer_role?(access[:role_name])
    end
    nil
  end

  def collaborator_access(repository, actor, token)
    return { permission: nil, role_name: nil } if actor.to_s.empty?

    body = github_json("/repos/#{repository}/collaborators/#{actor}/permission", token || current_token)
    raise OverrideError, "could not read permission for #{actor}" unless body.is_a?(Hash)

    { permission: body['permission'], role_name: body['role_name'] }
  end

  def current_token
    @current_token
  end

  def github_paginated(path, token)
    @current_token = token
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
    @current_token = token if token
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

  def parse_time(value)
    Time.parse(value.to_s) unless value.to_s.empty?
  end
end
