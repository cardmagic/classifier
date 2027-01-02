# frozen_string_literal: true

require_relative 'http'

module OracleGuard
  # GitHub returns at most 3000 files from /pulls/{n}/files. A list of 3000
  # cannot be told apart from a truncated list, so the check fails closed
  # before reviews are read. An override cannot pass this case.
  FILE_LIST_LIMIT = 3000

  class FilesError < StandardError; end

  module_function

  def fetch_pull(repository, token, pr_number)
    payload, = files_json("/repos/#{repository}/pulls/#{pr_number}", token)
    raise FilesError, 'GitHub API returned a pull request that is not an object' unless payload.is_a?(Hash)

    payload
  end

  def verify_pull!(pull, head_sha)
    head = pull['head']
    base = pull['base']
    raise FilesError, 'GitHub API returned a pull request without head and base objects' unless
      head.is_a?(Hash) && base.is_a?(Hash)
    raise FilesError, 'pull request head SHA does not match ORACLE_GUARD_HEAD' unless head['sha'] == head_sha
    raise FilesError, 'pull request base branch is not master' unless base['ref'] == 'master'
    raise FilesError, 'GitHub API returned a pull request without a base SHA' unless
      base['sha'].is_a?(String) && !base['sha'].empty?

    changed = pull['changed_files']
    raise FilesError, 'GitHub API returned a pull request without an integer changed_files count' unless
      changed.is_a?(Integer)
    raise FilesError, "GitHub API returned #{changed} changed files; the list may be truncated" if
      changed >= FILE_LIST_LIMIT
  end

  def verify_stable_pull!(before, after)
    raise FilesError, 'pull request base SHA changed while the file list was read' unless
      before.dig('base', 'sha') == after.dig('base', 'sha')
    raise FilesError, 'pull request changed_files count changed while the file list was read' unless
      before['changed_files'] == after['changed_files']
  end

  def reject_duplicate_filenames!(files)
    names = files.map { |entry| entry['filename'] }
    raise FilesError, 'GitHub API returned a duplicate filename in the pull request file list' unless
      names.uniq.size == names.size
  end

  def files_json(path, token)
    github_json_response(path, token)
  rescue ApiError => e
    raise FilesError, e.message
  end
end
