# frozen_string_literal: true

require 'minitest/autorun'

require_relative '../../script/oracle_guard'

# Independent fixture diffs for the oracle guard. These cases do not read the
# live classifier sources, so a weakened checker cannot hide behind them.
class OracleGuardFixtureTest < Minitest::Test
  def test_identical_fixture_passes
    files = fixture

    assert_empty OracleGuard.compare(files, files)
  end

  def test_strengthening_and_additions_pass
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST
                                                    .sub('assert_in_delta left, right, 0.0001',
                                                         'assert_in_delta left, right, 0.00001')
                                                    .sub('20.times', '40.times')
                                                    .sub('range(1, 10)', 'range(1, 20)')
                                                    .sub("ITERATIONS = Integer(ENV.fetch('RANTLY_COUNT', 50))",
                                                         "ITERATIONS = Integer(ENV.fetch('RANTLY_COUNT', 80))")
    head['test/property/extra_property_test.rb'] = <<~RUBY
      class ExtraPropertyTest
        def test_added
          assert_equal 1, 1
        end
      end
    RUBY
    head['lib/classifier/contracts/extra_checker.rb'] = <<~RUBY
      class ExtraChecker
        contract do
          ensures { true }
        end
        def check_extra
          true
        end
      end
    RUBY

    assert_empty OracleGuard.compare(fixture, head)
  end

  def test_unrelated_edit_and_unrelated_workflow_removal_pass
    base = fixture
    base['.github/workflows/context7-refresh.yml'] = "name: Context7 refresh\non: push\njobs:\n  refresh:\n    runs-on: ubuntu-latest\n"
    head = deep_dup(base)
    head.delete('.github/workflows/context7-refresh.yml')
    head['README.md'] = "unrelated\n"

    assert_empty OracleGuard.compare(base, head)
  end

  def test_assert_equal_changed_to_assert_fails
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST.sub('assert_equal left, right', 'assert left == right')

    assert_finding OracleGuard.compare(fixture, head), 'test/property/sample_property_test.rb', /assert_equal/
  end

  def test_second_matching_delta_loosened_fails
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST.sub(
      "assert_in_delta left, right, 0.0001\n    assert_in_delta other, right, 0.0001",
      "assert_in_delta left, right, 0.0001\n    assert_in_delta other, right, 0.01"
    )

    assert_finding OracleGuard.compare(fixture, head), 'test/property/sample_property_test.rb', /loosened/
  end

  def test_shortened_loop_among_longer_loops_fails
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST.sub('20.times', '10.times')

    assert_finding OracleGuard.compare(fixture, head), 'test/property/sample_property_test.rb', /20 iterations/
  end

  def test_divided_iteration_constant_fails
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST.sub(
      "ITERATIONS = Integer(ENV.fetch('RANTLY_COUNT', 50))",
      "ITERATIONS = Integer(ENV.fetch('RANTLY_COUNT', 50)) / 10"
    )

    assert_finding OracleGuard.compare(fixture, head), 'test/property/sample_property_test.rb', /ITERATIONS/
  end

  def test_unconditional_skip_fails
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST.sub(
      "skip 'disabled' unless enabled?",
      "skip 'disabled'"
    )

    assert_finding OracleGuard.compare(fixture, head), 'test/property/sample_property_test.rb', /unconditional skip/
  end

  def test_removed_assert_operator_fails
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST.sub("    assert_operator count, :>=, 0\n", '')

    findings = OracleGuard.compare(fixture, head)

    assert_finding findings, 'test/property/sample_property_test.rb', /assert_operator|bound or tolerance/
  end

  def test_loosened_assert_operator_bound_fails
    head = fixture
    head['test/property/sample_property_test.rb'] = PROPERTY_TEST.sub('assert_operator count, :>=, 0',
                                                                      'assert_operator count, :>=, -1')

    assert_finding OracleGuard.compare(fixture, head), 'test/property/sample_property_test.rb', /loosened/
  end

  def test_removed_proof_ruby_versions_from_matrix_fails
    head = fixture
    head['.github/workflows/ruby.yml'] = RUBY_WORKFLOW.sub("['3.4', '4.0', '4.1']", "['3.4']")

    assert_finding OracleGuard.compare(fixture, head), '.github/workflows/ruby.yml', /Ruby 4\.0, 4\.1|proof job no longer/
  end

  def test_raised_linux_ceiling_fails
    head = fixture
    head['benchmarks/resource_budget.rb'] = fixture['benchmarks/resource_budget.rb'].sub(
      'allocations: 200', 'allocations: 400'
    )

    assert_finding OracleGuard.compare(fixture, head), 'benchmarks/resource_budget.rb', /RUBY_3_4_LINUX_CEILINGS.*raised/
  end

  def test_maintain_role_override_is_accepted
    assert OracleGuard.override_allowed?(
      labels: ['oracle-override'], labeled_by: 'maintainer', permission: 'write', role_name: 'maintain'
    )
  end

  def test_write_role_override_is_rejected
    refute OracleGuard.override_allowed?(
      labels: ['oracle-override'], labeled_by: 'contributor', permission: 'write', role_name: 'write'
    )
  end

  private

  PROPERTY_TEST = <<~RUBY
    class SamplePropertyTest
      ITERATIONS = Integer(ENV.fetch('RANTLY_COUNT', 50))

      def setup
        skip 'disabled' unless enabled?
      end

      def test_sample
        20.times { range(1, 10) }
        30.times { true }
        left = 1
        right = 1
        other = 1
        count = 0
        assert_equal left, right
        assert_in_delta left, right, 0.0001
        assert_in_delta other, right, 0.0001
        assert_operator count, :>=, 0
      end
    end
  RUBY

  RUBY_WORKFLOW = <<~YAML
    name: Ruby
    on:
      pull_request:
        branches: [master]
    jobs:
      test:
        runs-on: ubuntu-latest
        strategy:
          matrix:
            ruby-version: ['3.4', '4.0', '4.1']
        steps:
          - run: bundle exec rake test
          - name: Verify proofs
            if: matrix.ruby-version == '4.0' || matrix.ruby-version == '4.1'
            run: bundle exec rake test:proofs
  YAML

  def fixture
    {
      'docs/adr/0001-contract-first-verification.md' => "ADR\n",
      'Rakefile' => <<~RUBY,
        PROOF_EXPECTATIONS = %w[Classifier::Bayes#increment_document_count].freeze
        PROOF_FILES = %w[lib/classifier/bayes.rb].freeze
      RUBY
      'test/verification/test_proof_inventory.rb' => <<~RUBY,
        class TrustmarkProofInventoryTest
          PROOF_FILES = {
            'lib/classifier/bayes.rb' => %w[Classifier::Bayes#increment_document_count]
          }.freeze
          def test_inventory; end
        end
      RUBY
      'benchmarks/resource_budget.rb' => <<~RUBY,
        CEILINGS = {
          training: { allocations: 100, seconds: 0.1 }
        }.freeze
        RUBY_3_4_LINUX_CEILINGS = {
          training: { allocations: 200, seconds: 0.1 }
        }.freeze
      RUBY
      'lib/classifier/contracts.rb' => <<~RUBY,
        class Checker
          contract do
            ensures { true }
          end
          def check_counts
            true
          end
        end
      RUBY
      'test/property/sample_property_test.rb' => PROPERTY_TEST,
      '.github/workflows/ruby.yml' => RUBY_WORKFLOW,
      '.github/workflows/oracle-guard.yml' => "jobs:\n  oracle-guard:\n    steps:\n      - run: ruby script/oracle_guard.rb\n",
      'script/oracle_guard.rb' => "puts 'guard'\n"
    }
  end

  def deep_dup(files)
    files.transform_values(&:dup)
  end

  def assert_finding(findings, path, pattern)
    match = findings.find { |finding| finding.path == path && finding.message.match?(pattern) }

    assert match, "expected #{path} #{pattern.inspect} in:\n#{findings.join("\n")}"
  end
end
