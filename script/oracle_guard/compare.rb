# frozen_string_literal: true

require_relative 'paths'
require_relative 'scan'
require_relative 'compare_checks'
require_relative 'compare_assertions'
require_relative 'compare_inventory'
require_relative 'compare_ci'

module OracleGuard
  module_function

  def compare(base_files, head_files)
    [
      compare_adr(base_files, head_files),
      compare_deleted_oracle_files(base_files, head_files),
      compare_contracts(base_files, head_files),
      compare_property_tests(base_files, head_files),
      compare_proof_inventory(base_files, head_files),
      compare_resource_budget(base_files, head_files),
      compare_harness_ci(base_files, head_files),
      compare_guard_self(base_files, head_files)
    ].flatten
  end

  def compare_adr(base_files, head_files)
    base = base_files[ADR_PATH]
    head = head_files[ADR_PATH]
    return [Finding.new(path: ADR_PATH, message: 'ADR was deleted')] if base && head.nil?
    return [] if base.nil? || base == head

    [Finding.new(path: ADR_PATH, message: 'ADR was edited')]
  end

  def compare_deleted_oracle_files(base_files, head_files)
    base_files.keys.select { |path| oracle_path?(path) && !head_files.key?(path) }.map do |path|
      Finding.new(path: path, message: 'oracle file was deleted')
    end
  end

  def compare_contracts(base_files, head_files)
    union_paths(base_files, head_files, &method(:contract_path?)).flat_map do |path|
      compare_contract_file(path, base_files[path], head_files[path])
    end
  end

  def compare_contract_file(path, base_src, head_src)
    status, payload = scan_pair(path, base_src, head_src, 'contract file was deleted')
    return payload unless status == :ok

    base, head = payload
    findings = missing_names(path, base[:methods], head[:methods], 'contract method')
    findings.concat(missing_names(path, base[:check_methods], head[:check_methods], 'contract checker'))
    if head[:contract_calls] < base[:contract_calls]
      findings << Finding.new(path: path,
                              message: "contract blocks decreased from #{base[:contract_calls]} to #{head[:contract_calls]}")
    end
    findings.concat(compare_skips(path, base, head))
    findings.concat(compare_tolerances_and_bounds(path, base, head))
    findings
  end

  def compare_property_tests(base_files, head_files)
    union_paths(base_files, head_files, &method(:property_path?)).flat_map do |path|
      compare_property_file(path, base_files[path], head_files[path])
    end
  end

  def compare_property_file(path, base_src, head_src)
    status, payload = scan_pair(path, base_src, head_src, 'property test file was deleted')
    return payload unless status == :ok

    base, head = payload
    findings = missing_names(path, base[:test_methods], head[:test_methods], 'property test')
    findings.concat(compare_skips(path, base, head))
    findings.concat(compare_case_counts(path, base, head))
    findings.concat(compare_iteration_counts(path, base, head))
    findings.concat(compare_generators(path, base, head))
    findings.concat(compare_tolerances_and_bounds(path, base, head))
    findings.concat(compare_assertions(path, base, head))
    findings
  end

  def compare_guard_self(base_files, head_files)
    findings = base_files.keys.select { |path| guard_path?(path) && !head_files.key?(path) }.map do |path|
      Finding.new(path: path, message: 'oracle-guard file was deleted')
    end
    findings.concat(compare_guard_workflow(base_files, head_files))
    findings
  end

  def compare_guard_workflow(base_files, head_files)
    base = base_files[GUARD_WORKFLOW]
    return [] if base.nil? || !base.include?('script/oracle_guard.rb')

    head = head_files[GUARD_WORKFLOW].to_s
    return [] if head.include?('oracle_guard.rb')

    [Finding.new(path: GUARD_WORKFLOW, message: 'oracle-guard workflow no longer runs the guard')]
  end

  def missing_names(path, base_names, head_names, kind)
    (base_names - head_names).map { |name| Finding.new(path: path, message: "#{kind} #{name} was deleted") }
  end

  def parse_findings(path, base, head)
    findings = []
    findings << Finding.new(path: path, message: "base file failed to parse: #{base[:error]}") if base[:error]
    findings << Finding.new(path: path, message: "head file failed to parse: #{head[:error]}") if head[:error]
    findings
  end

  def scan_pair(path, base_src, head_src, deleted_message)
    return [:skip, []] if base_src.nil?
    return [:findings, [Finding.new(path: path, message: deleted_message)]] if head_src.nil?

    base = scan_ruby(base_src)
    head = scan_ruby(head_src)
    return [:findings, parse_findings(path, base, head)] if base[:error] || head[:error]

    [:ok, [base, head]]
  end

  def union_paths(base_files, head_files, &)
    (base_files.keys | head_files.keys).select(&).sort
  end
end
