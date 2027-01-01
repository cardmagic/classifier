# frozen_string_literal: true

module OracleGuard
  module_function

  def collect_call(scan, node)
    name = node.name
    scan[:contract_calls] += 1 if name == :contract
    scan[:skip_calls] += 1 if SKIP_CALLS.include?(name)
    collect_times(scan, node) if name == :times
    collect_range(scan, node) if name == :range
    collect_env_default(scan, node) if name == :fetch
    collect_max_floor(scan, node) if name == :max
    collect_comparison(scan, node) if COMPARISON_OPS.include?(name)
    collect_delta_assertion(scan, node) if DELTA_ASSERTIONS.include?(name)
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

  def comparison_record(scan, node, numbers, rhs_numeric)
    {
      key: comparison_key(scan[:current_method], node.name, node),
      op: node.name,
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
