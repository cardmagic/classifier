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
  EXPECTED_ENV = {
    'ORACLE_GUARD_SOURCE' => 'api',
    'ORACLE_GUARD_HEAD' => '${{ github.event.pull_request.head.sha }}',
    'ORACLE_GUARD_PR_NUMBER' => '${{ github.event.pull_request.number }}',
    'GITHUB_TOKEN' => '${{ secrets.GITHUB_TOKEN }}'
  }.freeze
  PINNED_USES = /\A[^@]+@[0-9a-f]{40}\z/

  def test_workflow_loads_from_master
    assert_equal ['pull_request_target'], TRIGGERS.keys
    config = TRIGGERS.fetch('pull_request_target')

    assert_equal ['master'], config.fetch('branches')
    assert_equal EXPECTED_TYPES, config.fetch('types')

    checkout = STEPS.fetch(0)

    assert_equal '${{ github.sha }}', checkout.fetch('with').fetch('ref')
    refute_includes checkout.fetch('with').fetch('ref'), 'pull_request.head'
  end

  def test_top_level_permissions_are_exact_and_jobs_have_none
    assert_equal({ 'contents' => 'read', 'pull-requests' => 'read' }, WORKFLOW.fetch('permissions'))
    WORKFLOW.fetch('jobs').each_value { |job| refute job.key?('permissions') }
  end

  def test_exactly_one_job_named_oracle_guard
    jobs = WORKFLOW.fetch('jobs')

    assert_equal ['oracle-guard'], jobs.keys
    assert_equal 'oracle-guard', JOB.fetch('name')
  end

  def test_checkout_does_not_persist_credentials
    assert_equal false, STEPS.fetch(0).fetch('with').fetch('persist-credentials') # rubocop:disable Minitest/RefuteFalse
  end

  def test_exact_steps_are_checkout_ruby_and_the_api_checker
    assert_equal 3, STEPS.size
    assert STEPS[0]['uses'].start_with?('actions/checkout@')
    assert STEPS[1]['uses'].start_with?('ruby/setup-ruby@')
    assert_equal 'ruby script/oracle_guard.rb', STEPS[2].fetch('run')
  end

  def test_every_uses_is_pinned_to_a_commit_sha
    STEPS.each do |step|
      uses = step['uses']
      next if uses.nil?

      assert_match PINNED_USES, uses
    end
  end

  def test_api_step_env_keys_are_exact
    assert_equal EXPECTED_ENV, STEPS.fetch(2).fetch('env')
  end

  def test_no_step_fetches_or_interpolates_pull_request_code
    STEPS.each do |step|
      run = step['run'].to_s

      refute_includes run, 'git fetch'
      refute_includes run, 'refs/pull/'
      refute_includes run, '${{'
    end
  end
end
