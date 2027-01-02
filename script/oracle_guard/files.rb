# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'

module OracleGuard
  FILE_LIST_LIMIT = 3000
  FILE_PAGE_SIZE = 100
  FILE_STATUSES = %w[added removed modified renamed copied changed unchanged].freeze

  class FilesError < StandardError; end

  module_function

  def fetch_pull_files(repository:, token:, pr_number:)
    raise FilesError, 'file list check needs GITHUB_REPOSITORY, GITHUB_TOKEN, and the pull request number' if
      [repository, token, pr_number].any? { |value| value.to_s.empty? }

    files = []
    page = 1
    loop do
      batch = files_page("/repos/#{repository}/pulls/#{pr_number}/files?per_page=#{FILE_PAGE_SIZE}&page=#{page}", token)
      batch.each { |entry| validate_file_entry!(entry) }
      files.concat(batch)
      raise FilesError, "GitHub API returned #{FILE_LIST_LIMIT} files; the list may be truncated" if
        files.size >= FILE_LIST_LIMIT
      break if batch.size < FILE_PAGE_SIZE

      page += 1
    end
    files
  end

  def findings_from_pull_files(files)
    raise FilesError, 'GitHub API returned a non-list of pull request files' unless files.is_a?(Array)

    files.flat_map { |entry| findings_for_pull_file(entry) }
  end

  def findings_for_pull_file(entry)
    validate_file_entry!(entry)
    status = entry['status']
    changed_paths(entry).filter_map do |path|
      next unless api_protected_path?(path)

      Finding.new(path: path, message: "protected file was #{status}")
    end
  end

  def changed_paths(entry)
    [entry['filename'], entry['previous_filename']].compact.map(&:to_s).reject(&:empty?).uniq
  end

  def api_protected_path?(path)
    protected_path?(path) || workflow_path?(path)
  end

  def validate_file_entry!(entry)
    raise FilesError, 'GitHub API returned a file entry that is not an object' unless entry.is_a?(Hash)
    raise FilesError, 'GitHub API returned a file entry without a filename' if entry['filename'].to_s.empty?
    raise FilesError, "GitHub API returned an unexpected file status #{entry['status'].inspect}" unless
      FILE_STATUSES.include?(entry['status'].to_s)

    previous = entry['previous_filename']
    return if previous.nil? || previous.is_a?(String)

    raise FilesError, 'GitHub API returned a file entry with an unexpected previous_filename'
  end

  def files_page(path, token)
    batch = files_json(path, token)
    raise FilesError, "GitHub API returned a non-list for #{path}" unless batch.is_a?(Array)

    batch
  end

  def files_json(path, token)
    uri = URI("https://api.github.com#{path}")
    request = Net::HTTP::Get.new(uri)
    request['Accept'] = 'application/vnd.github+json'
    request['User-Agent'] = 'classifier-oracle-guard'
    request['Authorization'] = "Bearer #{token}" unless token.to_s.empty?
    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) { |http| http.request(request) }
    raise FilesError, "GitHub API #{path} failed with HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)
  rescue JSON::ParserError => e
    raise FilesError, "GitHub API #{path} returned invalid JSON: #{e.message}"
  rescue FilesError
    raise
  rescue StandardError => e
    raise FilesError, "GitHub API #{path} failed: #{e.message}"
  end
end
