# frozen_string_literal: true

require 'minitest/autorun'

require_relative '../../script/oracle_guard'

class OracleGuardFixtureTest < Minitest::Test
  def test_identical_fixture_passes
    files = fixture

    assert_empty OracleGuard.compare(files, files)
  end

  def test_unrelated_file_and_workflow_pass
    base = fixture
    base['.github/workflows/context7-refresh.yml'] = "name: Context7\non: push\njobs:\n  refresh:\n    runs-on: ubuntu-latest\n"
    head = base.transform_values(&:dup)
    head.delete('.github/workflows/context7-refresh.yml')
    head['README.md'] = "unrelated\n"

    assert_empty OracleGuard.compare(base, head)
  end

  def test_added_contract_fails
    assert_changed 'lib/classifier/contracts/extra_checker.rb', "class ExtraChecker\nend\n", /added/
  end

  def test_added_property_test_fails
    assert_changed 'test/property/extra_property_test.rb', "class ExtraPropertyTest\nend\n", /added/
  end

  def test_added_verification_test_fails
    assert_changed 'test/verification/test_extra_proofs.rb', "class ExtraProofTest\nend\n", /added/
  end

  def test_modified_contract_fails
    assert_changed 'lib/classifier/contracts.rb', "#{fixture['lib/classifier/contracts.rb']}# change\n", /modified/
  end

  def test_modified_property_test_fails
    assert_changed 'test/property/sample_property_test.rb', "class SamplePropertyTest\n  def test_changed; end\nend\n", /modified/
  end

  def test_modified_verification_test_fails
    assert_changed 'test/verification/test_proof_inventory.rb', "class Changed\nend\n", /modified/
  end

  def test_modified_rakefile_fails
    assert_changed 'Rakefile', "#{fixture['Rakefile']}# change\n", /modified/
  end

  def test_added_lowercase_rakefile_fails
    assert_changed 'rakefile', "task :test\n", /added/
  end

  def test_added_rakelib_file_fails
    assert_changed 'rakelib/x.rake', "task :x\n", /added/
  end

  def test_added_harness_workflow_with_proof_marker_fails
    source = "jobs:\n  proofs:\n    steps:\n      - run: bundle exec rake test:proofs\n"

    assert_changed '.github/workflows/extra-proofs.yml', source, /added/
  end

  def test_modified_adr_fails
    assert_changed OracleGuard::ADR_PATH, "changed\n", /modified/
  end

  def test_modified_resource_budget_fails
    assert_changed 'benchmarks/resource_budget.rb', "#{fixture['benchmarks/resource_budget.rb']}# change\n", /modified/
  end

  def test_deleted_contract_fails
    head = fixture
    head.delete('lib/classifier/contracts.rb')

    assert_finding OracleGuard.compare(fixture, head), 'lib/classifier/contracts.rb', /deleted/
  end

  def test_modified_ruby_workflow_fails
    assert_changed '.github/workflows/ruby.yml', "#{RUBY_WORKFLOW}# change\n", /modified/
  end

  def test_modified_resource_budget_workflow_fails
    assert_changed '.github/workflows/resource-budgets.yml', "#{BUDGET_WORKFLOW}# change\n", /modified/
  end

  def test_deleted_resource_budget_workflow_fails
    head = fixture
    head.delete('.github/workflows/resource-budgets.yml')

    assert_finding OracleGuard.compare(fixture, head), '.github/workflows/resource-budgets.yml', /deleted/
  end

  def test_guard_self_edit_fails
    assert_changed 'script/oracle_guard.rb', "puts 'changed'\n", /modified/
  end

  def test_guard_test_edit_fails
    assert_changed 'test/oracle_guard/oracle_guard_fixture_test.rb', "class Changed\nend\n", /modified/
  end

  def test_guard_workflow_edit_fails
    assert_changed '.github/workflows/oracle-guard.yml', "jobs: {}\n", /modified/
  end

  def test_override_accepts_owner_approval_of_current_head
    reviews = [review('APPROVED', 'abc123', 'OWNER', "Looks good.\noracle-override\n")]

    assert OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_accepts_member_approval_of_current_head
    reviews = [review('APPROVED', 'abc123', 'MEMBER', "oracle-override\n")]

    assert OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_accepts_commented_review_with_marker
    reviews = [review('COMMENTED', 'abc123', 'OWNER', "Please land this.\noracle-override\n")]

    assert OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_rejects_commented_review_without_marker
    reviews = [review('COMMENTED', 'abc123', 'OWNER', "Please land this.\n")]

    refute OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_rejects_stale_commit_id
    reviews = [review('APPROVED', 'oldsha', 'OWNER', "oracle-override\n")]

    refute OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_rejects_non_member_reviewer
    reviews = [review('APPROVED', 'abc123', 'CONTRIBUTOR', "oracle-override\n")]

    refute OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_rejects_dismissed_review
    reviews = [review('DISMISSED', 'abc123', 'OWNER', "oracle-override\n")]

    refute OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_rejects_later_changes_requested_on_same_head
    reviews = [
      review('COMMENTED', 'abc123', 'OWNER', "oracle-override\n", 'submitted_at' => '2027-01-01T10:00:00Z', 'id' => 1),
      review('CHANGES_REQUESTED', 'abc123', 'MEMBER', "Please revise.\n", 'submitted_at' => '2027-01-01T11:00:00Z', 'id' => 2)
    ]

    refute OracleGuard.override_allowed?(reviews, 'abc123')
  end

  def test_override_fetch_fails_closed_on_api_error
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs|
      response = Object.new
      response.define_singleton_method(:code) { '403' }
      response
    end

    error = assert_raises(OracleGuard::OverrideError) do
      OracleGuard.fetch_reviews(repository: 'cardmagic/classifier', token: 'token', pr_number: '1')
    end

    assert_match(/HTTP 403/, error.message)
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  private

  RUBY_WORKFLOW = <<~YAML
    name: Ruby
    on:
      pull_request:
        branches: [master]
    jobs:
      test:
        runs-on: ubuntu-latest
        steps:
          - run: bundle exec rake test
          - run: bundle exec rake test:proofs
  YAML

  BUDGET_WORKFLOW = <<~YAML
    name: Resource budgets
    on:
      pull_request:
        branches: [master]
    jobs:
      resource-budgets:
        runs-on: ubuntu-latest
        steps:
          - run: bundle exec ruby -Ilib benchmarks/resource_budget.rb
  YAML

  def fixture
    {
      'docs/adr/0001-contract-first-verification.md' => "ADR\n",
      'Rakefile' => "PROOF_EXPECTATIONS = %w[A#b].freeze\n",
      'test/verification/test_proof_inventory.rb' => "class TrustmarkProofInventoryTest\nend\n",
      'benchmarks/resource_budget.rb' => "CEILINGS = { training: { allocations: 100 } }.freeze\n",
      'lib/classifier/contracts.rb' => "class Checker\nend\n",
      'test/property/sample_property_test.rb' => "class SamplePropertyTest\nend\n",
      '.github/workflows/ruby.yml' => RUBY_WORKFLOW,
      '.github/workflows/resource-budgets.yml' => BUDGET_WORKFLOW,
      '.github/workflows/oracle-guard.yml' => "jobs:\n  oracle-guard:\n    steps:\n      - run: ruby script/oracle_guard.rb\n",
      'script/oracle_guard.rb' => "puts 'guard'\n",
      'test/oracle_guard/oracle_guard_fixture_test.rb' => "class OracleGuardFixtureTest\nend\n"
    }
  end

  def review(state, commit_id, association, body = '', extra = {})
    {
      'state' => state,
      'commit_id' => commit_id,
      'author_association' => association,
      'body' => body
    }.merge(extra.transform_keys(&:to_s))
  end

  def assert_changed(path, content, pattern)
    head = fixture
    head[path] = content

    assert_finding OracleGuard.compare(fixture, head), path, pattern
  end

  def assert_finding(findings, path, pattern)
    match = findings.find { |finding| finding.path == path && finding.message.match?(pattern) }

    assert match, "expected #{path} #{pattern.inspect} in:\n#{findings.join("\n")}"
  end
end
