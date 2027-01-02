# frozen_string_literal: true

require 'minitest/autorun'
require 'yaml'

class OracleGuardWorkflowTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  WORKFLOW = YAML.safe_load_file(File.join(ROOT, '.github/workflows/oracle-guard.yml'))
  JOB = WORKFLOW.fetch('jobs').fetch('oracle-guard')
  STEPS = JOB.fetch('steps')
  TRIGGERS = WORKFLOW.fetch(true)
  EXPECTED_TYPES = %w[opened synchronize reopened edited].freeze

  def test_only_pull_request_target_triggers_on_master
    assert_equal ['pull_request_target'], TRIGGERS.keys
    refute TRIGGERS.key?('pull_request')
    config = TRIGGERS.fetch('pull_request_target')

    assert_equal ['master'], config.fetch('branches')
    assert_equal EXPECTED_TYPES, config.fetch('types')
  end

  def test_top_level_permissions_are_exact_and_jobs_have_none
    assert_equal({ 'contents' => 'read', 'pull-requests' => 'read' }, WORKFLOW.fetch('permissions'))
    WORKFLOW.fetch('jobs').each_value { |job| refute job.key?('permissions') }
  end

  def test_exactly_one_job_named_oracle_guard
    jobs = WORKFLOW.fetch('jobs')

    assert_equal ['oracle-guard'], jobs.keys
    assert_equal 'oracle-guard', jobs.fetch('oracle-guard').fetch('name')
    refute JOB.key?('if') && JOB['if'].to_s.include?('github.event_name')
  end

  def test_checkout_uses_the_workflow_commit_without_credentials
    checkout = STEPS.find { |step| step['uses'].to_s.start_with?('actions/checkout@') }

    refute_nil checkout
    refute checkout.fetch('with').fetch('persist-credentials')
    assert_equal '${{ github.sha }}', checkout.fetch('with').fetch('ref')
    refute_equal '${{ github.event.pull_request.head.sha }}', checkout.fetch('with').fetch('ref')
  end

  def test_exact_steps_are_checkout_ruby_and_the_api_checker
    assert_equal 3, STEPS.size
    assert STEPS[0]['uses'].start_with?('actions/checkout@')
    assert_nil STEPS[0]['if']
    assert STEPS[1]['uses'].start_with?('ruby/setup-ruby@')
    assert_nil STEPS[1]['if']
    assert_nil STEPS[2]['if']
    assert_equal 'Reject a changed verification oracle from the file list', STEPS[2].fetch('name')
    assert_equal 'ruby script/oracle_guard.rb', STEPS[2].fetch('run')
  end

  def test_api_step_never_fetches_or_runs_head_code
    api_check = STEPS[2]
    env = api_check.fetch('env')

    refute_match(%r{refs/pull/}, api_check.fetch('run'))
    refute_match(/git fetch/, api_check.fetch('run'))
    refute(STEPS.any? { |step| step['run'].to_s.include?('git fetch') })
    refute(STEPS.any? { |step| step['run'].to_s.include?('refs/pull/') })
    STEPS.each { |step| refute_includes step['run'].to_s, '${{' }
    assert_equal 'api', env.fetch('ORACLE_GUARD_SOURCE')
    refute env.key?('ORACLE_GUARD_BASE')
    assert_equal '${{ github.event.pull_request.head.sha }}', env.fetch('ORACLE_GUARD_HEAD')
    assert_equal '${{ github.event.pull_request.number }}', env.fetch('ORACLE_GUARD_PR_NUMBER')
    assert_equal '${{ secrets.GITHUB_TOKEN }}', env.fetch('GITHUB_TOKEN')
  end

  def test_a_pull_request_that_edits_the_workflow_is_judged_by_this_file
    source = File.read(File.join(ROOT, '.github/workflows/oracle-guard.yml'))

    refute_match(/^\s*pull_request:\s*$/, source)
    assert_match(/^\s*pull_request_target:\s*$/, source)
    refute_includes source, 'ref: ${{ github.event.pull_request.head.sha }}'
    assert_includes source, 'ref: ${{ github.sha }}'
    assert_includes source, 'ORACLE_GUARD_SOURCE: api'
    assert_includes source, 'ORACLE_GUARD_HEAD: ${{ github.event.pull_request.head.sha }}'
  end
end
