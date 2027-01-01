# frozen_string_literal: true

require 'prism'
require_relative 'scan_calls'
require_relative 'scan_constants'

module OracleGuard
  CASE_CONSTANTS = %w[DEFAULT_CASES ITERATIONS CASES].freeze
  SKIP_CALLS = %i[skip omit pending flunk].freeze
  COMPARISON_OPS = %i[<= >= < > ==].freeze
  DELTA_ASSERTIONS = %i[assert_in_delta assert_in_epsilon refute_in_delta refute_in_epsilon].freeze
  OPERATOR_ASSERTIONS = %i[assert_operator refute_operator].freeze
  CONDITIONAL_NODES = [Prism::IfNode, Prism::UnlessNode].freeze

  module_function

  def scan_ruby(source)
    result = Prism.parse(source)
    return empty_scan.merge(error: result.errors.map(&:message).join('; ')) unless result.success?

    scan = empty_scan
    walk_scan(scan, result.value)
    %i[methods check_methods test_methods proof_expectations proof_files inventory_proofs].each do |key|
      scan[key] = scan[key].uniq
    end
    scan
  end

  def empty_scan
    {
      error: nil, methods: [], check_methods: [], test_methods: [], contract_calls: 0,
      skip_calls: 0, unconditional_skips: 0, case_constants: {}, rewritten_case_constants: [],
      env_defaults: {}, cases_floor_max: false, times_counts: [], numeric_ranges: [],
      range_calls: 0, comparisons: [], assertions: [],
      proof_expectations: [], proof_files: [], inventory_proofs: [], ceilings: nil, ceiling_sets: {},
      current_method: nil, condition_depth: 0
    }
  end

  def walk(node, &)
    return unless node

    yield node
    node.compact_child_nodes.each { |child| walk(child, &) }
  end

  def walk_scan(scan, node)
    return unless node

    if node.is_a?(Prism::DefNode)
      collect_def(scan, node)
      return
    end

    conditional = CONDITIONAL_NODES.any? { |klass| node.is_a?(klass) }
    scan[:condition_depth] += 1 if conditional
    collect_node(scan, node)
    node.compact_child_nodes.each { |child| walk_scan(scan, child) }
    scan[:condition_depth] -= 1 if conditional
  end

  def collect_node(scan, node)
    collect_call(scan, node) if node.is_a?(Prism::CallNode)
    collect_constant(scan, node) if node.is_a?(Prism::ConstantWriteNode)
  end

  def collect_def(scan, node)
    name = node.name.to_s
    scan[:methods] << name
    scan[:check_methods] << name if name.start_with?('check_')
    scan[:test_methods] << name if name.start_with?('test_')
    previous = scan[:current_method]
    scan[:current_method] = name
    node.compact_child_nodes.each { |child| walk_scan(scan, child) }
    scan[:current_method] = previous
  end

  def small_float?(number)
    number.is_a?(Float) && number.abs.positive? && number.abs < 1
  end

  def numeric_value(node)
    node.value if node.is_a?(Prism::IntegerNode) || node.is_a?(Prism::FloatNode)
  end

  def numeric_literals(node)
    values = []
    walk(node) do |child|
      value = numeric_value(child)
      values << value if value.is_a?(Numeric)
    end
    values
  end
end
