# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'

module OracleGuard
  OVERRIDE_LABEL = 'oracle-override'
  MAINTAINER_PERMISSIONS = %w[admin maintain].freeze

  module_function

  def override_allowed?(labels:, labeled_by:, permission:)
    return false unless Array(labels).map(&:to_s).include?(OVERRIDE_LABEL)
    return false if labeled_by.to_s.empty?

    MAINTAINER_PERMISSIONS.include?(permission.to_s)
  end

  def fetch_override_context(repository:, token:, pr_number:)
    return { labels: [], labeled_by: nil, permission: nil } if repository.to_s.empty? || pr_number.to_s.empty?

    labels = github_json("/repos/#{repository}/issues/#{pr_number}/labels", token).map { |label| label['name'] }
    events = github_paginated("/repos/#{repository}/issues/#{pr_number}/events", token)
    labeled = events.reverse.find { |event| event['event'] == 'labeled' && event.dig('label', 'name') == OVERRIDE_LABEL }
    actor = labeled&.dig('actor', 'login')
    permission = collaborator_permission(repository, actor, token)
    { labels: labels, labeled_by: actor, permission: permission }
  rescue StandardError
    { labels: [], labeled_by: nil, permission: nil }
  end

  def collaborator_permission(repository, actor, token)
    return nil if actor.to_s.empty?

    body = github_json("/repos/#{repository}/collaborators/#{actor}/permission", token)
    body['permission'] if body.is_a?(Hash)
  end

  def github_paginated(path, token)
    items = []
    page = 1
    loop do
      batch = github_json("#{path}?per_page=100&page=#{page}", token)
      break unless batch.is_a?(Array)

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
    return [] unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)
  end
end
