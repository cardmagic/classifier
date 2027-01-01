# frozen_string_literal: true

module OracleGuard
  ADR_PATH = 'docs/adr/0001-contract-first-verification.md'
  RAKEFILE_NAMES = %w[rakefile Rakefile rakefile.rb Rakefile.rb].freeze
  CONTRACT_DIR = 'lib/classifier/contracts'
  PROPERTY_DIR = 'test/property'
  VERIFICATION_DIR = 'test/verification'
  GUARD_TEST_DIR = 'test/oracle_guard'
  WORKFLOW_DIR = '.github/workflows'
  GUARD_DIR = 'script/oracle_guard'
  RAKELIB_DIR = 'rakelib'
  RESOURCE_BUDGET_PATH = 'benchmarks/resource_budget.rb'
  CONTRACT_ROOT = 'lib/classifier/contracts.rb'
  GUARD_SCRIPT = 'script/oracle_guard.rb'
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
      guard_path?(path) || path == WORKFLOW_DIR || harness_workflow?(path, base, head)
  end

  def loaded_path?(path)
    protected_path?(path) || workflow_path?(path)
  end

  def under_dir?(path, dir)
    path == dir || path.start_with?("#{dir}/")
  end

  def workflow_path?(path)
    under_dir?(path, WORKFLOW_DIR) && path.match?(/\.(ya?ml)\z/)
  end

  def rakefile_path?(path)
    RAKEFILE_NAMES.include?(path) || under_dir?(path, RAKELIB_DIR)
  end

  def contract_path?(path)
    path == CONTRACT_ROOT || under_dir?(path, CONTRACT_DIR)
  end

  def property_path?(path)
    under_dir?(path, PROPERTY_DIR)
  end

  def verification_path?(path)
    under_dir?(path, VERIFICATION_DIR)
  end

  def guard_path?(path)
    path == GUARD_SCRIPT || under_dir?(path, GUARD_DIR) ||
      under_dir?(path, GUARD_TEST_DIR) || path == GUARD_WORKFLOW
  end

  def harness_workflow?(path, base = nil, head = nil)
    return true if NAMED_WORKFLOWS.include?(path)
    return false unless workflow_path?(path)

    [base, head].compact.any? { |source| source.match?(HARNESS_MARKERS) }
  end
end
