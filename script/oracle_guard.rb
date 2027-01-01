# frozen_string_literal: true

# Compare a pull request with its base and fail when the verification oracle
# is removed or weakened. See docs/formal-verification.md for the override.
#
#   bundle exec ruby script/oracle_guard.rb
#
# Environment (all optional when run from a git checkout):
#   ORACLE_GUARD_BASE   base commit or ref (default: merge-base with origin/master)
#   ORACLE_GUARD_HEAD   head commit or ref (default: HEAD)
#   GITHUB_REPOSITORY, GITHUB_TOKEN, ORACLE_GUARD_PR_NUMBER
#                       used to verify a maintainer oracle-override label

require 'optparse'
require_relative 'oracle_guard/compare'
require_relative 'oracle_guard/repository'
require_relative 'oracle_guard/override'

# Mechanical diff of the verification oracle against a pull request base.
module OracleGuard
  module_function

  def run(argv = ARGV, env = ENV, repo_root = Dir.pwd)
    options = parse_options(argv)
    base = options[:base] || env['ORACLE_GUARD_BASE'] || default_base(repo_root)
    head = options[:head] || env['ORACLE_GUARD_HEAD'] || 'HEAD'
    merge_base = git_merge_base(base, head, repo_root)
    findings = compare(load_git_tree(merge_base, repo_root), load_git_tree(head, repo_root))
    report_and_exit(findings, env)
  end

  def parse_options(argv)
    options = {}
    OptionParser.new do |parser|
      parser.on('--base REF') { |value| options[:base] = value }
      parser.on('--head REF') { |value| options[:head] = value }
    end.parse(argv)
    options
  end

  def report_and_exit(findings, env)
    if findings.empty?
      puts 'oracle-guard: no weakening of the verification oracle'
      return 0
    end

    context = fetch_override_context(
      repository: env['GITHUB_REPOSITORY'],
      token: env['GITHUB_TOKEN'] || env['ORACLE_GUARD_GITHUB_TOKEN'],
      pr_number: env['ORACLE_GUARD_PR_NUMBER'] || env['GITHUB_PR_NUMBER']
    )
    if override_allowed?(**context)
      puts "oracle-guard: maintainer override #{OVERRIDE_LABEL} is in effect (applied by #{context[:labeled_by]})"
      findings.each { |finding| puts "  #{finding}" }
      return 0
    end

    warn 'oracle-guard: the verification oracle was weakened'
    findings.each { |finding| warn "  #{finding}" }
    warn "Apply the #{OVERRIDE_LABEL} label as a repository maintainer to accept this change."
    1
  end
end

exit OracleGuard.run if $PROGRAM_NAME == __FILE__
