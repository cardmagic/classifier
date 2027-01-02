# frozen_string_literal: true

require 'minitest/autorun'

class OracleGuardWorkflowTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  WORKFLOW = File.read(File.join(ROOT, '.github/workflows/oracle-guard.yml'))
  CHECKER_FILES = Dir[File.join(ROOT, 'script/oracle_guard.rb'), File.join(ROOT, 'script/oracle_guard/*.rb')].freeze

  def test_workflow_keeps_the_required_check_name
    names = WORKFLOW.scan(/^\s+name: oracle-guard\s*$/)

    assert_equal 2, names.size
  end

  def test_transition_workflow_adds_pull_request_target_and_keeps_pull_request
    assert_match(/^on:\n(?:.*\n)*?  pull_request:\n/, WORKFLOW)
    assert_match(/^  pull_request_target:\n/, WORKFLOW)
    assert_match(/types: \[opened, synchronize, reopened, edited\]/, WORKFLOW)
    assert_match(/branches: \[ "master" \]/, WORKFLOW)
  end

  def test_permissions_stay_read_only
    assert_match(/^permissions:\n  contents: read\n  pull-requests: read\n/, WORKFLOW)
  end

  def test_pull_request_target_job_never_checks_out_or_fetches_the_head
    target_job = job_block('oracle-guard-api')

    refute_match(/ref: \$\{\{ github\.event\.pull_request\.head/, target_job)
    refute_match(%r{refs/pull/}, target_job)
    refute_match(/git fetch/, target_job)
    assert_match(/ref: \$\{\{ github\.event\.pull_request\.base\.sha \}\}/, target_job)
    assert_match(/ORACLE_GUARD_SOURCE: api/, target_job)
  end

  def test_run_scripts_do_not_interpolate_pull_request_fields
    WORKFLOW.scan(/run: \|\n((?:        .*\n)+)/).flatten.each do |script|
      refute_match(/\$\{\{\s*github\.event\.pull_request\.(title|body|head\.ref|head\.label)/, script)
    end
  end

  def test_api_checker_never_reads_the_working_tree_for_pull_request_content
    source = File.read(File.join(ROOT, 'script/oracle_guard/files.rb'))

    refute_match(/load_git_tree|git_merge_base|Open3|ls-tree|git show/, source)
    assert_match(%r{/pulls/#\{pr_number\}/files}, source)
  end

  def test_checker_entry_point_can_run_from_the_api_without_git
    source = File.read(File.join(ROOT, 'script/oracle_guard.rb'))

    assert_match(/ORACLE_GUARD_SOURCE/, source)
    CHECKER_FILES.each { |path| assert File.file?(path), "missing #{path}" }
  end

  private

  def job_block(job_id)
    match = WORKFLOW.match(/^  #{Regexp.escape(job_id)}:\n(?:    .*\n)+/)

    refute_nil match, "missing job #{job_id}"
    match[0]
  end
end
