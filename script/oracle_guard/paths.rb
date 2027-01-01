# frozen_string_literal: true

module OracleGuard
  ADR_PATH = 'docs/adr/0001-contract-first-verification.md'
  RAKEFILE_PATH = 'Rakefile'
  RAKEFILE_NAMES = %w[rakefile Rakefile rakefile.rb Rakefile.rb].freeze
  RAKELIB_PREFIX = 'rakelib/'
  RESOURCE_BUDGET_PATH = 'benchmarks/resource_budget.rb'
  CONTRACT_ROOT = 'lib/classifier/contracts.rb'
  CONTRACT_DIR_PREFIX = 'lib/classifier/contracts/'
  PROPERTY_DIR_PREFIX = 'test/property/'
  VERIFICATION_DIR_PREFIX = 'test/verification/'
  GUARD_TEST_DIR_PREFIX = 'test/oracle_guard/'
  WORKFLOW_DIR_PREFIX = '.github/workflows/'
  GUARD_SCRIPT = 'script/oracle_guard.rb'
  GUARD_DIR_PREFIX = 'script/oracle_guard/'
  GUARD_WORKFLOW = '.github/workflows/oracle-guard.yml'
  RESOURCE_BUDGET_WORKFLOW = '.github/workflows/resource-budgets.yml'
  RUBY_WORKFLOW = '.github/workflows/ruby.yml'
  HARNESS_MARKERS = /test:proofs|test:consumer|resource_budget/
  NAMED_WORKFLOWS = [RUBY_WORKFLOW, RESOURCE_BUDGET_WORKFLOW, GUARD_WORKFLOW].freeze

  Finding = Struct.new(:path, :message, keyword_init: true) do
    def to_s
      "#{path}: #{message}"
    end
  end

  module_function

  def protected_path?(path, base = nil, head = nil)
    contract_path?(path) || property_path?(path) || verification_path?(path) ||
      rakefile_path?(path) || path == ADR_PATH || path == RESOURCE_BUDGET_PATH ||
      guard_path?(path) || harness_workflow?(path, base, head)
  end

  def loaded_path?(path)
    protected_path?(path) || workflow_path?(path)
  end

  def workflow_path?(path)
    path.start_with?(WORKFLOW_DIR_PREFIX) && path.match?(/\.(ya?ml)\z/)
  end

  def rakefile_path?(path)
    RAKEFILE_NAMES.include?(path) || path.start_with?(RAKELIB_PREFIX)
  end

  def contract_path?(path)
    path == CONTRACT_ROOT || path.start_with?(CONTRACT_DIR_PREFIX)
  end

  def property_path?(path)
    path.start_with?(PROPERTY_DIR_PREFIX)
  end

  def verification_path?(path)
    path.start_with?(VERIFICATION_DIR_PREFIX)
  end

  def guard_path?(path)
    path == GUARD_SCRIPT || path.start_with?(GUARD_DIR_PREFIX) ||
      path.start_with?(GUARD_TEST_DIR_PREFIX) || path == GUARD_WORKFLOW
  end

  def harness_workflow?(path, base = nil, head = nil)
    return true if NAMED_WORKFLOWS.include?(path)
    return false unless workflow_path?(path)

    [base, head].compact.any? { |source| source.match?(HARNESS_MARKERS) }
  end
end
