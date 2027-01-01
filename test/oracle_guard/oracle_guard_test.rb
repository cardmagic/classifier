# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'open3'
require 'tmpdir'

require_relative '../../script/oracle_guard'

class OracleGuardTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_current_repository_does_not_weaken_itself
    files = working_tree_oracle

    assert_empty OracleGuard.compare(files, files)
  end

  def test_adding_a_contract_property_test_and_proof_passes
    base = sample_oracle
    head = sample_oracle
    head['lib/classifier/contracts/extra_checker.rb'] = <<~RUBY
      module Classifier
        module Contracts
          class ExtraChecker
            contract do
              ensures { true }
            end
            def check_extra
              true
            end
          end
        end
      end
    RUBY
    head['test/property/extra_property_test.rb'] = <<~RUBY
      class ExtraPropertyTest
        DEFAULT_CASES = 50
        def test_new_property
          DEFAULT_CASES.times { range(1, 8) }
        end
      end
    RUBY
    head['Rakefile'] = base['Rakefile'].sub(
      'Classifier::TFIDF::TermMath#ngram_window_count',
      "Classifier::TFIDF::TermMath#ngram_window_count\n  Classifier::TFIDF::TermMath#extra_helper"
    )
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub('range(1, 100)', 'range(1, 120)')
    head['benchmarks/resource_budget.rb'] = base['benchmarks/resource_budget.rb'].sub('27659', '20000')
    head['lib/classifier/contracts.rb'] = base['lib/classifier/contracts.rb'].sub(
      '(probabilities.values.sum - 1.0).abs <= 1e-9',
      '(probabilities.values.sum - 1.0).abs <= 1e-12'
    )

    assert_empty OracleGuard.compare(base, head)
  end

  def test_deleted_contract_file_fails
    base = sample_oracle
    head = sample_oracle
    head.delete('lib/classifier/contracts/runtime_checker.rb')

    assert_finding OracleGuard.compare(base, head), 'lib/classifier/contracts/runtime_checker.rb', /deleted/
  end

  def test_deleted_contract_method_fails
    base = sample_oracle
    head = sample_oracle
    head['lib/classifier/contracts.rb'] = base['lib/classifier/contracts.rb'].sub(/def check_bayes_counts.*?end\n/m, '')

    assert_finding OracleGuard.compare(base, head), 'lib/classifier/contracts.rb', /check_bayes_counts/
  end

  def test_removed_contract_block_fails
    base = sample_oracle
    head = sample_oracle
    head['lib/classifier/contracts.rb'] = base['lib/classifier/contracts.rb'].sub(/contract do.*?end\n/m, '')

    assert_finding OracleGuard.compare(base, head), 'lib/classifier/contracts.rb', /contract blocks decreased/
  end

  def test_skipped_property_test_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub(
      'def test_classification_is_deterministic',
      "def test_classification_is_deterministic\n    skip 'later'"
    )

    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /skip/
  end

  def test_deleted_property_test_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub(
      'def test_classification_is_deterministic',
      'def helper_classification_is_deterministic'
    )

    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /test_classification_is_deterministic/
  end

  def test_lowered_property_cases_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/count_and_score_contracts_test.rb'] =
      base['test/property/count_and_score_contracts_test.rb'].sub('DEFAULT_CASES = 50', 'DEFAULT_CASES = 10')

    assert_finding OracleGuard.compare(base, head), 'test/property/count_and_score_contracts_test.rb', /DEFAULT_CASES lowered/
  end

  def test_lowered_iterations_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] =
      base['test/property/property_test.rb'].sub("ENV.fetch('RANTLY_COUNT', 50)", "ENV.fetch('RANTLY_COUNT', 5)")

    findings = OracleGuard.compare(base, head)

    assert_finding findings, 'test/property/property_test.rb', /ITERATIONS|RANTLY_COUNT/
  end

  def test_fewer_literal_iterations_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub('30.times', '3.times')

    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /30 iterations/
  end

  def test_narrowed_generator_range_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub('range(1, 100)', 'range(1, 10)')

    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /range 1\.\.100/
  end

  def test_loosened_contract_tolerance_fails
    base = sample_oracle
    head = sample_oracle
    head['lib/classifier/contracts.rb'] = base['lib/classifier/contracts.rb'].sub(
      '(probabilities.values.sum - 1.0).abs <= 1e-9',
      '(probabilities.values.sum - 1.0).abs <= 1e-6'
    )

    assert_finding OracleGuard.compare(base, head), 'lib/classifier/contracts.rb', /loosened/
  end

  def test_loosened_property_delta_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub('0.0001', '0.01')

    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /loosened/
  end

  def test_removed_proof_expectation_fails
    base = sample_oracle
    head = sample_oracle
    head['Rakefile'] = base['Rakefile'].sub("  Classifier::TFIDF::TermMath#ngram_window_count\n", '')

    assert_finding OracleGuard.compare(base, head), 'Rakefile', /ngram_window_count/
  end

  def test_removed_inventory_proof_fails
    base = sample_oracle
    head = sample_oracle
    head['test/verification/test_proof_inventory.rb'] =
      base['test/verification/test_proof_inventory.rb'].sub("      Classifier::TFIDF::TermMath#ngram_window_count\n", '')

    assert_finding OracleGuard.compare(base, head), 'test/verification/test_proof_inventory.rb', /ngram_window_count/
  end

  def test_raised_resource_budget_fails
    base = sample_oracle
    head = sample_oracle
    head['benchmarks/resource_budget.rb'] = base['benchmarks/resource_budget.rb'].sub('allocations: 27_659', 'allocations: 40_000')

    assert_finding OracleGuard.compare(base, head), 'benchmarks/resource_budget.rb', /raised/
  end

  def test_raised_linux_resource_budget_fails
    base = sample_oracle
    head = sample_oracle
    original = base['benchmarks/resource_budget.rb']
    changed = original.sub('allocations: 57_635', 'allocations: 80_000')
    head['benchmarks/resource_budget.rb'] = changed

    refute_equal original, changed
    assert_finding OracleGuard.compare(base, head), 'benchmarks/resource_budget.rb', /RUBY_3_4_LINUX_CEILINGS.*raised/
  end

  def test_removed_linux_resource_budget_fails
    base = sample_oracle
    head = sample_oracle
    head['benchmarks/resource_budget.rb'] = base['benchmarks/resource_budget.rb'].sub(
      /RUBY_3_4_LINUX_CEILINGS = \{.*?\}\.freeze\n/m, ''
    )

    assert_finding OracleGuard.compare(base, head), 'benchmarks/resource_budget.rb', /RUBY_3_4_LINUX_CEILINGS were removed/
  end

  def test_removed_resource_budget_workflow_fails
    base = sample_oracle
    head = sample_oracle
    head.delete('.github/workflows/resource-budgets.yml')

    assert_finding OracleGuard.compare(base, head), '.github/workflows/resource-budgets.yml', /harness CI job resource-budgets/
  end

  def test_edited_adr_fails
    base = sample_oracle
    head = sample_oracle
    head[OracleGuard::ADR_PATH] = "#{base[OracleGuard::ADR_PATH]}\nExtra sentence.\n"

    assert_finding OracleGuard.compare(base, head), OracleGuard::ADR_PATH, /edited/
  end

  def test_removed_harness_ci_job_fails
    base = sample_oracle
    head = sample_oracle
    head['.github/workflows/ruby.yml'] = base['.github/workflows/ruby.yml'].sub(/^  test:\n(?:    .*\n)+/, '')

    assert_finding OracleGuard.compare(base, head), '.github/workflows/ruby.yml', /harness CI job test/
  end

  def test_second_matching_delta_loosened_fails
    base = sample_oracle
    head = sample_oracle
    original = base['test/property/property_test.rb']
    changed = original.sub(
      "assert_in_delta scores1['B'], scores2['B'], 0.0001,",
      "assert_in_delta scores1['B'], scores2['B'], 0.01,"
    )
    head['test/property/property_test.rb'] = changed

    refute_equal original, changed
    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /loosened/
  end

  def test_one_shortened_twenty_iteration_loop_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub('20.times', '10.times')

    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /20 iterations/
  end

  def test_unconditional_setup_skip_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/count_and_score_contracts_test.rb'] =
      base['test/property/count_and_score_contracts_test.rb'].sub(
        "skip 'Trustmark is disabled in this process' unless trustmark_enabled?",
        "skip 'Trustmark is disabled in this process'"
      )

    assert_finding OracleGuard.compare(base, head), 'test/property/count_and_score_contracts_test.rb', /unconditional skip/
  end

  def test_removed_assert_operator_fails
    base = sample_oracle
    head = sample_oracle
    original = base['test/property/property_test.rb']
    changed = original.sub("assert_operator count, :>=, 0, 'Word counts should never be negative'\n", '')
    head['test/property/property_test.rb'] = changed

    refute_equal original, changed
    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /assert_operator|bound or tolerance/
  end

  def test_divided_iterations_fails
    base = sample_oracle
    head = sample_oracle
    head['test/property/property_test.rb'] = base['test/property/property_test.rb'].sub(
      "ITERATIONS = Integer(ENV.fetch('RANTLY_COUNT', 50))",
      "ITERATIONS = Integer(ENV.fetch('RANTLY_COUNT', 50)) / 10"
    )

    assert_finding OracleGuard.compare(base, head), 'test/property/property_test.rb', /ITERATIONS/
  end

  def test_removed_unrelated_workflow_passes
    base = sample_oracle
    head = sample_oracle
    head.delete('.github/workflows/context7-refresh.yml')

    assert_empty OracleGuard.compare(base, head)
  end

  def test_removed_proof_matrix_versions_fails
    base = sample_oracle
    head = sample_oracle
    head['.github/workflows/ruby.yml'] = base['.github/workflows/ruby.yml'].gsub("'4.0', '4.1'", "'3.4'")

    assert_finding OracleGuard.compare(base, head), '.github/workflows/ruby.yml', /proof job no longer runs/
  end

  def test_removed_proof_step_fails
    base = sample_oracle
    head = sample_oracle
    head['.github/workflows/ruby.yml'] = base['.github/workflows/ruby.yml'].gsub('test:proofs', 'test:consumer')

    assert_finding OracleGuard.compare(base, head), '.github/workflows/ruby.yml', /test:proofs/
  end

  def test_maintainer_override_is_accepted
    assert OracleGuard.override_allowed?(labels: ['oracle-override'], labeled_by: 'cardmagic', permission: 'admin')
    assert OracleGuard.override_allowed?(
      labels: ['oracle-override'], labeled_by: 'maintainer', permission: 'write', role_name: 'maintain'
    )
  end

  def test_non_maintainer_override_is_rejected
    refute OracleGuard.override_allowed?(labels: ['oracle-override'], labeled_by: 'contributor', permission: 'write')
    refute OracleGuard.override_allowed?(labels: ['oracle-override'], labeled_by: 'contributor', permission: 'read')
    refute OracleGuard.override_allowed?(labels: [], labeled_by: 'cardmagic', permission: 'admin')
    refute OracleGuard.override_allowed?(labels: ['oracle-override'], labeled_by: nil, permission: 'admin')
  end

  def test_cli_compares_git_trees_and_fails_on_weakening
    Dir.mktmpdir do |dir|
      write_tree(dir, sample_oracle)
      git(dir, 'init')
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'base')
      File.write(File.join(dir, OracleGuard::ADR_PATH), "changed\n")
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'weaken')

      output, status = Open3.capture2e(
        { 'ORACLE_GUARD_BASE' => 'HEAD~1', 'ORACLE_GUARD_HEAD' => 'HEAD' },
        'ruby', File.join(ROOT, 'script/oracle_guard.rb'),
        chdir: dir
      )

      refute_predicate status, :success?, output
      assert_match(/ADR was edited/, output)
    end
  end

  def test_cli_passes_when_the_oracle_is_unchanged
    Dir.mktmpdir do |dir|
      write_tree(dir, sample_oracle)
      File.write(File.join(dir, 'README.md'), "hello\n")
      git(dir, 'init')
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'base')
      File.write(File.join(dir, 'README.md'), "hello again\n")
      git(dir, 'add', '.')
      git(dir, '-c', 'user.email=dev@example.com', '-c', 'user.name=Dev', 'commit', '-m', 'docs')

      output, status = Open3.capture2e(
        { 'ORACLE_GUARD_BASE' => 'HEAD~1', 'ORACLE_GUARD_HEAD' => 'HEAD' },
        'ruby', File.join(ROOT, 'script/oracle_guard.rb'),
        chdir: dir
      )

      assert_predicate status, :success?, output
      assert_match(/no weakening/, output)
    end
  end

  private

  def assert_finding(findings, path, pattern)
    match = findings.find { |finding| finding.path == path && finding.message.match?(pattern) }

    assert match, "expected #{path} #{pattern.inspect} in:\n#{findings.join("\n")}"
  end

  def sample_oracle
    working_tree_oracle
  end

  def working_tree_oracle
    files = {}
    Dir.chdir(ROOT) do
      paths = [
        OracleGuard::ADR_PATH,
        OracleGuard::RAKEFILE_PATH,
        OracleGuard::PROOF_INVENTORY_TEST,
        OracleGuard::RESOURCE_BUDGET_PATH,
        OracleGuard::CONTRACT_ROOT,
        *Dir['lib/classifier/contracts/*.rb'],
        *Dir['test/property/*.rb'],
        *Dir['test/verification/*.rb'],
        *Dir['.github/workflows/*.{yml,yaml}'],
        'script/oracle_guard.rb',
        *Dir['script/oracle_guard/*.rb'],
        '.github/workflows/oracle-guard.yml'
      ]
      paths.each do |path|
        files[path] = File.read(path) if File.file?(path)
      end
    end
    files
  end

  def write_tree(dir, files)
    files.each do |path, content|
      full = File.join(dir, path)
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, content)
    end
  end

  def git(dir, *)
    output, status = Open3.capture2e('git', *, chdir: dir)

    assert_predicate status, :success?, output
  end
end
