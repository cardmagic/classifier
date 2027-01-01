# frozen_string_literal: true

require 'minitest/autorun'
require 'time'

require_relative '../../script/oracle_guard'

class OracleGuardFixtureTest < Minitest::Test
  def test_identical_fixture_passes
    files = fixture

    assert_empty OracleGuard.compare(files, files)
  end

  def test_adding_new_oracle_files_passes
    head = fixture
    head['lib/classifier/contracts/extra_checker.rb'] = "class ExtraChecker\nend\n"
    head['test/property/extra_property_test.rb'] = "class ExtraPropertyTest\nend\n"
    head['test/verification/test_extra_proofs.rb'] = "class ExtraProofTest\nend\n"

    assert_empty OracleGuard.compare(fixture, head)
  end

  def test_tightened_resource_ceiling_passes
    head = fixture
    head['benchmarks/resource_budget.rb'] = BUDGET.sub('allocations: 27_659', 'allocations: 20_000')

    assert_empty OracleGuard.compare(fixture, head)
  end

  def test_unrelated_file_and_workflow_pass
    base = fixture
    base['.github/workflows/context7-refresh.yml'] = "name: Context7\non: push\njobs:\n  refresh:\n    runs-on: ubuntu-latest\n"
    head = base.transform_values(&:dup)
    head.delete('.github/workflows/context7-refresh.yml')
    head['README.md'] = "unrelated\n"
    head['.github/workflows/ruby.yml'] = RUBY_WORKFLOW.sub('bundle exec rubocop', 'bundle exec rubocop --format simple')

    assert_empty OracleGuard.compare(base, head)
  end

  def test_modified_contract_fails
    assert_modified 'lib/classifier/contracts.rb', "#{fixture['lib/classifier/contracts.rb']}# change\n"
  end

  def test_modified_property_test_fails
    assert_modified 'test/property/sample_property_test.rb', "class SamplePropertyTest\n  def test_changed; end\nend\n"
  end

  def test_modified_verification_test_fails
    assert_modified 'test/verification/test_proof_inventory.rb', "class TrustmarkProofInventoryTest\n  def test_changed; end\nend\n"
  end

  def test_modified_rakefile_fails
    assert_modified 'Rakefile', "#{fixture['Rakefile']}# change\n"
  end

  def test_modified_adr_fails
    assert_modified OracleGuard::ADR_PATH, "changed\n"
  end

  def test_deleted_contract_fails
    head = fixture
    head.delete('lib/classifier/contracts.rb')

    assert_finding OracleGuard.compare(fixture, head), 'lib/classifier/contracts.rb', /deleted/
  end

  def test_raised_resource_ceiling_fails
    head = fixture
    head['benchmarks/resource_budget.rb'] = BUDGET.sub('allocations: 27_659', 'allocations: 40_000')

    assert_finding OracleGuard.compare(fixture, head), 'benchmarks/resource_budget.rb', /modified/
  end

  def test_non_ceiling_budget_edit_fails
    head = fixture
    head['benchmarks/resource_budget.rb'] = BUDGET.sub('REPETITIONS = 5', 'REPETITIONS = 1')

    assert_finding OracleGuard.compare(fixture, head), 'benchmarks/resource_budget.rb', /modified/
  end

  def test_disabled_proof_step_fails
    head = fixture
    head['.github/workflows/ruby.yml'] = RUBY_WORKFLOW.sub(
      "if: matrix.ruby-version == '4.0' || matrix.ruby-version == '4.1'\n        run: bundle exec rake test:proofs",
      "if: false\n        run: bundle exec rake test:proofs"
    )

    assert_finding OracleGuard.compare(fixture, head), '.github/workflows/ruby.yml', /modified/
  end

  def test_continue_on_error_budget_step_fails
    head = fixture
    head['.github/workflows/resource-budgets.yml'] = BUDGET_WORKFLOW.sub(
      'run: bundle exec ruby -Ilib benchmarks/resource_budget.rb',
      "continue-on-error: true\n        run: bundle exec ruby -Ilib benchmarks/resource_budget.rb"
    )

    assert_finding OracleGuard.compare(fixture, head), '.github/workflows/resource-budgets.yml', /modified/
  end

  def test_removed_resource_budget_workflow_fails
    head = fixture
    head.delete('.github/workflows/resource-budgets.yml')

    assert_finding OracleGuard.compare(fixture, head), '.github/workflows/resource-budgets.yml', /deleted/
  end

  def test_guard_self_edit_fails
    head = fixture
    head['script/oracle_guard.rb'] = "puts 'changed'\n"

    assert_finding OracleGuard.compare(fixture, head), 'script/oracle_guard.rb', /modified/
  end

  def test_guard_test_edit_fails
    head = fixture
    head['test/oracle_guard/oracle_guard_fixture_test.rb'] = "class Changed\nend\n"

    assert_finding OracleGuard.compare(fixture, head), 'test/oracle_guard/oracle_guard_fixture_test.rb', /modified/
  end

  def test_guard_workflow_edit_fails
    head = fixture
    head['.github/workflows/oracle-guard.yml'] = "jobs:\n  oracle-guard:\n    steps:\n      - run: exit 0\n"

    assert_finding OracleGuard.compare(fixture, head), '.github/workflows/oracle-guard.yml', /modified/
  end

  def test_override_accepts_maintain_after_latest_push
    assert OracleGuard.override_allowed?(override_context(
                                           labeled_by: 'maintainer', permission: 'write', role_name: 'maintain',
                                           labeled_at: '2027-01-01T12:00:00Z'
                                         ))
  end

  def test_override_accepts_admin_confirmation_of_current_head
    context = override_context(
      labeled_by: 'owner', permission: 'admin', role_name: 'admin', labeled_at: '2027-01-01T10:00:00Z'
    )
    context[:confirmed_sha] = 'abc123'

    assert OracleGuard.override_allowed?(context)
  end

  def test_override_rejects_stale_label_and_write_role
    stale = override_context(
      labeled_by: 'maintainer', permission: 'write', role_name: 'maintain', labeled_at: '2027-01-01T10:00:00Z'
    )
    stale[:head_sha] = 'new'

    refute OracleGuard.override_allowed?(stale)
    refute OracleGuard.override_allowed?(override_context(
                                           labeled_by: 'contributor', permission: 'write', role_name: 'write',
                                           labeled_at: '2027-01-01T12:00:00Z'
                                         ))
  end

  private

  BUDGET = <<~RUBY
    REPETITIONS = 5
    CEILINGS = {
      training: { allocations: 27_659, seconds: 0.075 }
    }.freeze
    RUBY_3_4_LINUX_CEILINGS = {
      training: { allocations: 57_635, seconds: 0.075 }
    }.freeze
  RUBY

  RUBY_WORKFLOW = <<~YAML
    name: Ruby
    on:
      pull_request:
        branches: [master]
    jobs:
      lint:
        runs-on: ubuntu-latest
        steps:
          - run: bundle exec rubocop
        env:
          RUBY: '3.4'
      test:
        runs-on: ubuntu-latest
        steps:
          - run: bundle exec rake test
          - name: Verify proofs
            if: matrix.ruby-version == '4.0' || matrix.ruby-version == '4.1'
            run: bundle exec rake test:proofs
          - name: Consumer mode
            if: matrix.ruby-version == '4.1'
            run: bundle exec rake test:consumer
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
      'benchmarks/resource_budget.rb' => BUDGET,
      'lib/classifier/contracts.rb' => "class Checker\nend\n",
      'test/property/sample_property_test.rb' => "class SamplePropertyTest\nend\n",
      '.github/workflows/ruby.yml' => RUBY_WORKFLOW,
      '.github/workflows/resource-budgets.yml' => BUDGET_WORKFLOW,
      '.github/workflows/oracle-guard.yml' => "jobs:\n  oracle-guard:\n    steps:\n      - run: ruby script/oracle_guard.rb\n",
      'script/oracle_guard.rb' => "puts 'guard'\n",
      'test/oracle_guard/oracle_guard_fixture_test.rb' => "class OracleGuardFixtureTest\nend\n"
    }
  end

  def override_context(labeled_by:, permission:, role_name:, labeled_at:)
    {
      labels: ['oracle-override'],
      labeled_by: labeled_by,
      permission: permission,
      role_name: role_name,
      labeled_at: Time.parse(labeled_at),
      head_changed_at: Time.parse('2027-01-01T11:00:00Z'),
      head_sha: 'abc123',
      confirmed_sha: nil
    }
  end

  def assert_modified(path, content)
    head = fixture
    head[path] = content

    assert_finding OracleGuard.compare(fixture, head), path, /modified/
  end

  def assert_finding(findings, path, pattern)
    match = findings.find { |finding| finding.path == path && finding.message.match?(pattern) }

    assert match, "expected #{path} #{pattern.inspect} in:\n#{findings.join("\n")}"
  end
end
