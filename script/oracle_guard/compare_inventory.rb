# frozen_string_literal: true

module OracleGuard
  module_function

  def compare_proof_inventory(base_files, head_files)
    compare_rakefile_proofs(base_files[RAKEFILE_PATH], head_files[RAKEFILE_PATH]) +
      compare_inventory_test(base_files[PROOF_INVENTORY_TEST], head_files[PROOF_INVENTORY_TEST]) +
      compare_verification_tests(base_files, head_files)
  end

  def compare_rakefile_proofs(base_src, head_src)
    status, payload = scan_pair(RAKEFILE_PATH, base_src, head_src, 'Rakefile was deleted')
    return payload unless status == :ok

    base, head = payload
    missing_names(RAKEFILE_PATH, base[:proof_expectations], head[:proof_expectations], 'proof expectation') +
      missing_names(RAKEFILE_PATH, base[:proof_files], head[:proof_files], 'proof file')
  end

  def compare_inventory_test(base_src, head_src)
    status, payload = scan_pair(PROOF_INVENTORY_TEST, base_src, head_src, 'proof inventory test was deleted')
    return payload unless status == :ok

    base, head = payload
    missing_names(PROOF_INVENTORY_TEST, base[:inventory_proofs], head[:inventory_proofs], 'inventory proof') +
      missing_names(PROOF_INVENTORY_TEST, base[:test_methods], head[:test_methods], 'proof inventory test')
  end

  def compare_verification_tests(base_files, head_files)
    verification = ->(path) { path.start_with?('test/verification/') && path.end_with?('.rb') }
    union_paths(base_files, head_files, &verification).flat_map do |path|
      next [] if path == PROOF_INVENTORY_TEST

      status, payload = scan_pair(path, base_files[path], head_files[path], 'verification test file was deleted')
      next payload unless status == :ok

      base, head = payload
      missing_names(path, base[:test_methods], head[:test_methods], 'verification test') + compare_skips(path, base, head)
    end
  end

  def compare_resource_budget(base_files, head_files)
    status, payload = scan_pair(RESOURCE_BUDGET_PATH, base_files[RESOURCE_BUDGET_PATH], head_files[RESOURCE_BUDGET_PATH],
                                'resource budget file was deleted')
    return payload unless status == :ok

    compare_ceiling_sets(payload[0][:ceiling_sets], payload[1][:ceiling_sets])
  end

  def compare_ceiling_sets(base_sets, head_sets)
    base_sets.flat_map do |name, base_ceilings|
      compare_ceilings(name, base_ceilings, head_sets[name])
    end
  end

  def compare_ceilings(name, base_ceilings, head_ceilings)
    return [] if base_ceilings.nil?
    return [Finding.new(path: RESOURCE_BUDGET_PATH, message: "#{name} were removed")] if head_ceilings.nil?

    base_ceilings.flat_map { |phase, metrics| compare_phase_ceilings(name, phase, metrics, head_ceilings[phase]) }
  end

  def compare_phase_ceilings(name, phase, metrics, head_metrics)
    return [Finding.new(path: RESOURCE_BUDGET_PATH, message: "#{name} phase #{phase} was removed")] if head_metrics.nil?

    metrics.filter_map { |metric, value| ceiling_finding(name, phase, metric, value, head_metrics[metric]) }
  end

  def ceiling_finding(name, phase, metric, value, head_value)
    if head_value.nil?
      Finding.new(path: RESOURCE_BUDGET_PATH, message: "#{name} #{phase}.#{metric} was removed")
    elsif head_value > value
      Finding.new(path: RESOURCE_BUDGET_PATH, message: "#{name} #{phase}.#{metric} raised from #{value} to #{head_value}")
    end
  end
end
