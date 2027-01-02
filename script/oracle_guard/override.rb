# frozen_string_literal: true

require_relative 'http'

module OracleGuard
  OVERRIDE_ASSOCIATIONS = %w[OWNER MEMBER].freeze
  OVERRIDE_STATES = %w[APPROVED COMMENTED].freeze
  OVERRIDE_MARKER = 'oracle-override'

  class OverrideError < StandardError; end

  module_function

  def override_allowed?(reviews, head_sha)
    list = Array(reviews)
    list.any? { |review| override_review?(review, head_sha) && !revoked_after?(list, review, head_sha) }
  end

  def revoked_after?(reviews, override, head_sha)
    reviews.any? { |review| changes_requested_after?(review, override, head_sha) }
  end

  def changes_requested_after?(review, override, head_sha)
    review.is_a?(Hash) &&
      review['state'] == 'CHANGES_REQUESTED' &&
      review['commit_id'] == head_sha &&
      OVERRIDE_ASSOCIATIONS.include?(review['author_association'].to_s) &&
      review_after?(review, override)
  end

  def review_after?(later, earlier)
    later_time = later['submitted_at'].to_s
    earlier_time = earlier['submitted_at'].to_s
    return later['id'].to_i > earlier['id'].to_i if later_time.empty? || earlier_time.empty? || later_time == earlier_time

    later_time > earlier_time
  end

  def override_review?(review, head_sha)
    return false if head_sha.to_s.empty?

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
    validate_github_ids!(repository, token, pr_number, OverrideError)
    github_paginated("/repos/#{repository}/pulls/#{pr_number}/reviews", token)
  rescue ApiError => e
    raise OverrideError, e.message
  end

  REVIEW_LIST_LIMIT = 10_000

  def github_paginated(path, token)
    items = []
    next_path = "#{path}?per_page=100"
    loop do
      batch, response = github_json_response(next_path, token)
      raise OverrideError, "GitHub API returned a non-list for #{path}" unless batch.is_a?(Array)

      items.concat(batch)
      raise OverrideError, "GitHub API returned more than #{REVIEW_LIST_LIMIT} reviews" if
        items.size > REVIEW_LIST_LIMIT

      nxt = github_next_link(response)
      raise OverrideError, 'GitHub API returned a short review page that still has rel=next' if
        batch.size < 100 && nxt
      break unless nxt

      next_path = nxt
    end
    items
  rescue ApiError => e
    raise OverrideError, e.message
  end
end
