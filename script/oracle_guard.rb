# frozen_string_literal: true

# Compare a pull request with its base and fail when a protected oracle file
# is added, modified, or deleted. See docs/formal-verification.md.
#
#   ruby script/oracle_guard.rb
#
# Environment:
#   ORACLE_GUARD_BASE   base commit or ref (default: origin/master or master)
#   ORACLE_GUARD_HEAD   head commit or ref (default: HEAD)
#   ORACLE_GUARD_SOURCE unset, empty, git, or api
#   GITHUB_REPOSITORY, GITHUB_TOKEN, ORACLE_GUARD_PR_NUMBER
#                       used to verify an override review of the current head

require_relative 'oracle_guard/compare'
require_relative 'oracle_guard/repository'
require_relative 'oracle_guard/http'
require_relative 'oracle_guard/link'
require_relative 'oracle_guard/override'
require_relative 'oracle_guard/pull'
require_relative 'oracle_guard/files'

# Fail-closed diff of the verification oracle against a pull request base.
module OracleGuard
  ALLOWED_SOURCES = ['', 'git', 'api'].freeze

  module_function

  def run(_argv = ARGV, env = ENV, repo_root = Dir.pwd)
    source = env['ORACLE_GUARD_SOURCE'].to_s
    unless ALLOWED_SOURCES.include?(source)
      warn "oracle-guard: unexpected ORACLE_GUARD_SOURCE #{source.inspect}"
      return 1
    end
    return run_from_api(env) if source == 'api'

    base = env['ORACLE_GUARD_BASE'] || default_base(repo_root)
    head = env['ORACLE_GUARD_HEAD'] || 'HEAD'
    merge_base = git_merge_base(base, head, repo_root)
    findings = compare(load_git_tree(merge_base, repo_root), load_git_tree(head, repo_root))
    report_and_exit(findings, env, resolve_sha(head, repo_root))
  end

  def run_from_api(env)
    files = fetch_pull_files(
      repository: env['GITHUB_REPOSITORY'],
      token: env['GITHUB_TOKEN'],
      pr_number: env['ORACLE_GUARD_PR_NUMBER'],
      head_sha: env['ORACLE_GUARD_HEAD']
    )
    report_and_exit(findings_from_pull_files(files), env, env['ORACLE_GUARD_HEAD'].to_s)
  rescue FilesError => e
    warn "oracle-guard: file list check failed: #{e.message}"
    1
  end

  def resolve_sha(ref, repo_root)
    output, status = Open3.capture2('git', '-C', repo_root, 'rev-parse', ref)
    raise "git rev-parse failed for #{ref}" unless status.success?

    output.strip
  end

  def report_and_exit(findings, env, head_sha)
    if findings.empty?
      puts 'oracle-guard: protected oracle files are unchanged'
      return 0
    end

    begin
      reviews = fetch_reviews(
        repository: env['GITHUB_REPOSITORY'],
        token: env['GITHUB_TOKEN'],
        pr_number: env['ORACLE_GUARD_PR_NUMBER']
      )
    rescue OverrideError => e
      warn "oracle-guard: override check failed: #{e.message}"
      findings.each { |finding| warn "  #{finding}" }
      return 1
    end

    if override_allowed?(reviews, head_sha)
      puts "oracle-guard: override review is in effect for #{head_sha}"
      findings.each { |finding| puts "  #{finding}" }
      return 0
    end

    warn 'oracle-guard: a protected oracle file was added, modified, or deleted'
    findings.each { |finding| warn "  #{finding}" }
    warn 'An OWNER or MEMBER must submit a review of the current head with a line that is exactly oracle-override.'
    1
  end
end

exit OracleGuard.run if $PROGRAM_NAME == __FILE__
