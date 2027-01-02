# frozen_string_literal: true

require_relative 'http'

module OracleGuard
  FILE_LIST_LIMIT = 3000
  FILE_PAGE_SIZE = 100
  FILE_STATUSES = %w[added removed modified renamed copied changed unchanged].freeze

  class FilesError < StandardError; end

  module_function

  def fetch_pull_files(repository:, token:, pr_number:, head_sha:, base_sha:)
    validate_github_ids!(repository, token, pr_number, FilesError)
    raise FilesError, 'API check needs the pull request head SHA' if head_sha.to_s.empty?
    raise FilesError, 'API check needs the checked out base SHA' if base_sha.to_s.empty?

    before = fetch_pull(repository, token, pr_number)
    verify_pull!(before, head_sha, base_sha)
    files = paginate_pull_files(repository, token, pr_number)
    after = fetch_pull(repository, token, pr_number)
    verify_pull!(after, head_sha, base_sha)
    raise FilesError, "collected #{files.size} files but the pull request reports #{after['changed_files']}" unless
      files.size == after['changed_files']

    files
  rescue ApiError => e
    raise FilesError, e.message
  end

  def fetch_pull(repository, token, pr_number)
    payload, = files_json("/repos/#{repository}/pulls/#{pr_number}", token)
    raise FilesError, 'GitHub API returned a pull request that is not an object' unless payload.is_a?(Hash)

    payload
  end

  def verify_pull!(pull, head_sha, base_sha)
    head = pull['head']
    base = pull['base']
    raise FilesError, 'GitHub API returned a pull request without head and base objects' unless
      head.is_a?(Hash) && base.is_a?(Hash)
    raise FilesError, 'pull request head SHA does not match ORACLE_GUARD_HEAD' unless head['sha'] == head_sha
    raise FilesError, 'pull request base branch is not master' unless base['ref'] == 'master'
    raise FilesError, 'pull request base SHA does not match the checked out base' unless base['sha'] == base_sha

    changed = pull['changed_files']
    raise FilesError, 'GitHub API returned a pull request without an integer changed_files count' unless
      changed.is_a?(Integer)
    raise FilesError, "GitHub API returned #{changed} changed files; the list may be truncated" if
      changed >= FILE_LIST_LIMIT
  end

  def paginate_pull_files(repository, token, pr_number)
    files = []
    path = "/repos/#{repository}/pulls/#{pr_number}/files?per_page=#{FILE_PAGE_SIZE}"
    loop do
      batch, response = files_json(path, token)
      raise FilesError, "GitHub API returned a non-list for #{path}" unless batch.is_a?(Array)

      batch.each { |entry| validate_file_entry!(entry) }
      files.concat(batch)
      raise FilesError, "GitHub API returned #{FILE_LIST_LIMIT} files; the list may be truncated" if
        files.size >= FILE_LIST_LIMIT

      nxt = github_next_link(response)
      raise FilesError, 'GitHub API returned a short file page that still has rel=next' if
        batch.size < FILE_PAGE_SIZE && nxt
      break unless nxt

      path = nxt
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
    [entry['filename'], entry['previous_filename']].compact.uniq
  end

  def api_protected_path?(path)
    protected_path?(path) || workflow_path?(path)
  end

  def validate_file_entry!(entry)
    raise FilesError, 'GitHub API returned a file entry that is not an object' unless entry.is_a?(Hash)
    raise FilesError, 'GitHub API returned a file entry without a filename' unless
      entry['filename'].is_a?(String) && !entry['filename'].empty?
    raise FilesError, "GitHub API returned an unexpected file status #{entry['status'].inspect}" unless
      entry['status'].is_a?(String) && FILE_STATUSES.include?(entry['status'])

    validate_previous_filename!(entry)
  end

  def validate_previous_filename!(entry)
    previous = entry['previous_filename']
    if entry['status'] == 'renamed'
      raise FilesError, 'GitHub API returned a renamed file without previous_filename' unless
        previous.is_a?(String) && !previous.empty?

      return
    end
    return if previous.nil?
    raise FilesError, 'GitHub API returned a file entry with an unexpected previous_filename' unless
      previous.is_a?(String)
  end

  def files_json(path, token)
    github_json_response(path, token)
  rescue ApiError => e
    raise FilesError, e.message
  end
end
