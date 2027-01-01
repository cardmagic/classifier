# frozen_string_literal: true

module OracleGuard
  ADR_PATH = 'docs/adr/0001-contract-first-verification.md'
  RAKEFILE_PATH = 'Rakefile'
  PROOF_INVENTORY_TEST = 'test/verification/test_proof_inventory.rb'
  RESOURCE_BUDGET_PATH = 'benchmarks/resource_budget.rb'
  CONTRACT_ROOT = 'lib/classifier/contracts.rb'
  CONTRACT_DIR_PREFIX = 'lib/classifier/contracts/'
  PROPERTY_DIR_PREFIX = 'test/property/'
  WORKFLOW_DIR_PREFIX = '.github/workflows/'
  GUARD_SCRIPT = 'script/oracle_guard.rb'
  GUARD_DIR_PREFIX = 'script/oracle_guard/'
  GUARD_WORKFLOW = '.github/workflows/oracle-guard.yml'

  Finding = Struct.new(:path, :message, keyword_init: true) do
    def to_s
      "#{path}: #{message}"
    end
  end

  module_function

  def oracle_path?(path)
    contract_path?(path) || property_path?(path) || path == RAKEFILE_PATH ||
      path == PROOF_INVENTORY_TEST || path.start_with?('test/verification/') ||
      path == RESOURCE_BUDGET_PATH || path == ADR_PATH || guard_path?(path)
  end

  def loaded_path?(path)
    oracle_path?(path) || workflow_path?(path)
  end

  def workflow_path?(path)
    path.start_with?(WORKFLOW_DIR_PREFIX) && path.match?(/\.(ya?ml)\z/)
  end

  def contract_path?(path)
    path == CONTRACT_ROOT || (path.start_with?(CONTRACT_DIR_PREFIX) && path.end_with?('.rb'))
  end

  def property_path?(path)
    path.start_with?(PROPERTY_DIR_PREFIX) && path.end_with?('.rb')
  end

  def guard_path?(path)
    path == GUARD_SCRIPT || path.start_with?(GUARD_DIR_PREFIX) || path == GUARD_WORKFLOW
  end
end
