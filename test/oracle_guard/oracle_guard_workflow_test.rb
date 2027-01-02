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

  def test_triggers_and_branches
    assert_equal %w[pull_request pull_request_target], TRIGGERS.keys
    TRIGGERS.each_value do |config|
      assert_equal ['master'], config.fetch('branches')
      assert_equal EXPECTED_TYPES, config.fetch('types')
    end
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

  def test_checkout_uses_the_base_sha_without_credentials
    checkout = STEPS.find { |step| step['uses'].to_s.start_with?('actions/checkout@') }

    refute_nil checkout
    refute checkout.fetch('with').fetch('persist-credentials')
    assert_equal '${{ github.event.pull_request.base.sha }}', checkout.fetch('with').fetch('ref')
  end

  def test_step_conditions_and_run_strings
    fetch = step_named('Fetch the pull request base and head commits')
    git_check = step_named('Reject a changed verification oracle from git trees')
    api_check = step_named('Reject a changed verification oracle from the file list')

    assert_equal "github.event_name == 'pull_request'", fetch.fetch('if')
    assert_equal "github.event_name == 'pull_request'", git_check.fetch('if')
    assert_equal "github.event_name == 'pull_request_target'", api_check.fetch('if')
    STEPS.each do |step|
      run = step['run']
      refute_nil run if step['name'].to_s.start_with?('Reject', 'Fetch')

      refute_includes run.to_s, '${{'
    end
  end

  def test_pull_request_target_steps_never_fetch_or_run_head_code
    api_check = step_named('Reject a changed verification oracle from the file list')

    refute_match(%r{refs/pull/}, api_check.fetch('run'))
    refute_match(/git fetch/, api_check.fetch('run'))
    assert_equal 'ruby script/oracle_guard.rb', api_check.fetch('run')
    assert_equal "github.event_name == 'pull_request_target'", api_check.fetch('if')
  end

  def test_pull_request_target_env_and_allowed_steps
    env = step_named('Reject a changed verification oracle from the file list').fetch('env')

    assert_equal 'api', env.fetch('ORACLE_GUARD_SOURCE')
    refute env.key?('ORACLE_GUARD_BASE')
    assert_equal '${{ github.event.pull_request.head.sha }}', env.fetch('ORACLE_GUARD_HEAD')
    assert_equal '${{ github.event.pull_request.number }}', env.fetch('ORACLE_GUARD_PR_NUMBER')
    assert_equal '${{ secrets.GITHUB_TOKEN }}', env.fetch('GITHUB_TOKEN')
  end

  def test_exact_steps_that_run_under_pull_request_target
    runnable = STEPS.reject { |step| step['if'] == "github.event_name == 'pull_request'" }

    assert_equal 3, runnable.size
    assert runnable[0]['uses'].start_with?('actions/checkout@')
    assert_nil runnable[0]['if']
    assert_equal '${{ github.event.pull_request.base.sha }}', runnable[0].fetch('with').fetch('ref')
    assert runnable[1]['uses'].start_with?('ruby/setup-ruby@')
    assert_nil runnable[1]['if']
    assert_equal "github.event_name == 'pull_request_target'", runnable[2].fetch('if')
    assert_equal 'ruby script/oracle_guard.rb', runnable[2].fetch('run')
  end

  private

  def step_named(name)
    step = STEPS.find { |candidate| candidate['name'] == name }

    refute_nil step, "missing step #{name}"
    step
  end
end
