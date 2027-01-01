# frozen_string_literal: true

require_relative 'paths'
require_relative 'compare_ci'

module OracleGuard
  module_function

  def compare(base_files, head_files)
    findings = []
    findings.concat(compare_protected_files(base_files, head_files))
    findings.concat(compare_resource_budget(base_files, head_files))
    findings.concat(compare_harness_ci(base_files, head_files))
    findings
  end

  def compare_protected_files(base_files, head_files)
    paths = (base_files.keys | head_files.keys).select { |path| protected_content_path?(path) }.sort
    paths.filter_map do |path|
      base = base_files[path]
      head = head_files[path]
      next if base.nil?
      next Finding.new(path: path, message: 'protected file was deleted') if head.nil?
      next if base == head

      Finding.new(path: path, message: 'protected file was modified')
    end
  end

  def compare_resource_budget(base_files, head_files)
    base = base_files[RESOURCE_BUDGET_PATH]
    head = head_files[RESOURCE_BUDGET_PATH]
    return [] if base.nil?
    return [Finding.new(path: RESOURCE_BUDGET_PATH, message: 'protected file was deleted')] if head.nil?
    return [] if base == head
    return [] if tightened_ceilings_only?(base, head)

    [Finding.new(path: RESOURCE_BUDGET_PATH, message: 'protected file was modified')]
  end

  def tightened_ceilings_only?(base, head)
    base_ceilings = extract_ceilings(base)
    head_ceilings = extract_ceilings(head)
    return false if base_ceilings.nil? || head_ceilings.nil?
    return false unless ceiling_skeleton(base) == ceiling_skeleton(head)
    return false unless (base_ceilings.keys - head_ceilings.keys).empty?

    tightened = false
    base_ceilings.each do |key, value|
      head_value = head_ceilings[key]
      return false if head_value > value

      tightened = true if head_value < value
    end
    tightened
  end

  def extract_ceilings(source)
    ceilings = {}
    source.scan(/([A-Z0-9_]*CEILINGS)\s*=\s*\{(.*?)^\s*\}/m) do |name, body|
      body.scan(/([A-Za-z0-9_]+):\s*\{([^}]*)\}/) do |phase, metrics|
        metrics.scan(/([A-Za-z0-9_]+):\s*([0-9][0-9_]*(?:\.[0-9]+)?)/) do |metric, value|
          ceilings["#{name}.#{phase}.#{metric}"] = numeric_literal(value)
        end
      end
    end
    ceilings.empty? ? nil : ceilings
  end

  def ceiling_skeleton(source)
    source.gsub(/(allocations|seconds):\s*[0-9][0-9_]*(?:\.[0-9]+)?/, '\1: N')
  end

  def numeric_literal(text)
    text.include?('.') ? Float(text) : Integer(text.delete('_'))
  end
end
