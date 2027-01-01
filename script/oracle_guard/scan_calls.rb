# frozen_string_literal: true

module OracleGuard
  module_function

  def collect_call(scan, node)
    name = node.name
    scan[:contract_calls] += 1 if name == :contract
    collect_skip(scan) if SKIP_CALLS.include?(name)
    collect_assertion(scan, node) if assertion_call?(name)
    collect_generated_input(scan, node)
    collect_bound(scan, node)
  end

  def collect_generated_input(scan, node)
    name = node.name
    collect_times(scan, node) if name == :times
    collect_range(scan, node) if name == :range
    collect_env_default(scan, node) if name == :fetch
    collect_max_floor(scan, node) if name == :max
  end

  def collect_bound(scan, node)
    name = node.name
    collect_comparison(scan, node) if COMPARISON_OPS.include?(name)
    collect_delta_assertion(scan, node) if DELTA_ASSERTIONS.include?(name)
    collect_operator_assertion(scan, node) if OPERATOR_ASSERTIONS.include?(name)
  end

  def collect_skip(scan)
    scan[:skip_calls] += 1
    scan[:unconditional_skips] += 1 if scan[:condition_depth].to_i.zero?
  end

  def assertion_call?(name)
    text = name.to_s
    text == 'assert' || text == 'refute' || text.start_with?('assert_', 'refute_')
  end

  def collect_assertion(scan, node)
    scan[:assertions] << { method: scan[:current_method], name: node.name.to_s, source: node.slice }
  end

  def collect_operator_assertion(scan, node)
    args = node.arguments&.arguments || []
    return unless args.size >= 3 && args[1].is_a?(Prism::SymbolNode)

    operator = args[1].unescaped.to_sym
    numbers = numeric_literals(args[2])
    numbers = numeric_literals(node) if numbers.empty?
    return if numbers.empty?

    scan[:comparisons] << comparison_record(scan, node, numbers, numeric_value(args[2]).is_a?(Numeric), operator)
  end

  def collect_times(scan, node)
    value = numeric_value(node.receiver)
    scan[:times_counts] << value if value.is_a?(Integer)
  end

  def collect_range(scan, node)
    args = node.arguments&.arguments || []
    return unless args.size == 2

    scan[:range_calls] += 1
    min = numeric_value(args[0])
    max = numeric_value(args[1])
    scan[:numeric_ranges] << [min, max] if min.is_a?(Numeric) && max.is_a?(Numeric)
  end

  def collect_env_default(scan, node)
    args = node.arguments&.arguments || []
    return unless args.size == 2 && args[0].is_a?(Prism::StringNode)

    env_name = args[0].unescaped
    return unless %w[CONTRACT_PROPERTY_CASES RANTLY_COUNT].include?(env_name)

    value = numeric_value(args[1])
    scan[:env_defaults][env_name] = value if value.is_a?(Integer)
  end

  def collect_max_floor(scan, node)
    receiver = node.receiver
    return unless receiver.is_a?(Prism::ArrayNode)

    slices = receiver.elements.map(&:slice)
    scan[:cases_floor_max] = true if slices.any? { |slice| slice.include?('DEFAULT_CASES') }
  end

  def collect_comparison(scan, node)
    args = node.arguments&.arguments || []
    numbers = numeric_literals(node)
    return if numbers.empty?

    scan[:comparisons] << comparison_record(scan, node, numbers, numeric_value(args[0]).is_a?(Numeric))
  end

  def collect_delta_assertion(scan, node)
    args = node.arguments&.arguments || []
    value = numeric_value(args[2])
    return unless value.is_a?(Numeric)

    scan[:comparisons] << comparison_record(scan, node, [value], true)
  end

  def comparison_record(scan, node, numbers, rhs_numeric, operator = node.name)
    {
      key: comparison_key(scan[:current_method], operator, node),
      op: operator,
      numbers: numbers,
      rhs_numeric: rhs_numeric,
      source: node.slice
    }
  end

  def comparison_key(method_name, operator, node)
    normalized = node.slice.gsub(/-?\d+(?:_\d+)*(?:\.\d+(?:_\d+)*)?(?:[eE][+-]?\d+)?/, 'N')
    "#{method_name}:#{operator}:#{normalized}"
  end
end
