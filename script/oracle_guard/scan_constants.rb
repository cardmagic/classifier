# frozen_string_literal: true

module OracleGuard
  module_function

  def collect_constant(scan, node)
    name = node.name.to_s
    value_node = unwrap_freeze(node.value)
    record_case_constant(scan, name, value_node) if CASE_CONSTANTS.include?(name)
    scan[:proof_expectations] = string_array(value_node) if name == 'PROOF_EXPECTATIONS'
    scan[:proof_files] = string_array(value_node) if name == 'PROOF_FILES' && value_node.is_a?(Prism::ArrayNode)
    scan[:inventory_proofs] = inventory_proofs(value_node) if name == 'PROOF_FILES' && value_node.is_a?(Prism::HashNode)
    record_ceiling_set(scan, name, value_node) if ceiling_constant?(name)
  end

  def record_case_constant(scan, name, value_node)
    floor = case_floor(value_node)
    if floor
      scan[:case_constants][name] = floor
    else
      scan[:rewritten_case_constants] << name
    end
  end

  def case_floor(node)
    node = unwrap_freeze(node)
    integer = numeric_value(node)
    return integer if integer.is_a?(Integer)
    return nil unless node.is_a?(Prism::CallNode)

    env_fetch_floor(node) || max_floor_value(node)
  end

  def env_fetch_floor(node)
    return unless node.name == :Integer

    fetch = node.arguments&.arguments&.first
    return unless fetch.is_a?(Prism::CallNode) && fetch.name == :fetch

    args = fetch.arguments&.arguments || []
    numeric_value(args[1]) if args.size == 2
  end

  def max_floor_value(node)
    return unless node.name == :max && node.receiver.is_a?(Prism::ArrayNode)

    node.receiver.elements.filter_map { |element| case_floor(element) }.max
  end

  def unwrap_freeze(node)
    return node.receiver if node.is_a?(Prism::CallNode) && node.name == :freeze

    node
  end

  def string_array(node)
    return [] unless node.is_a?(Prism::ArrayNode)

    node.elements.filter_map { |element| element.unescaped if element.is_a?(Prism::StringNode) }
  end

  def inventory_proofs(node)
    node.elements.each_with_object([]) do |assoc, proofs|
      proofs.concat(string_array(assoc.value)) if assoc.is_a?(Prism::AssocNode)
    end
  end

  def ceiling_constant?(name)
    name == 'CEILINGS' || name.end_with?('_CEILINGS')
  end

  def record_ceiling_set(scan, name, value_node)
    ceilings = ceilings_hash(value_node)
    scan[:ceiling_sets][name] = ceilings
    scan[:ceilings] = ceilings if name == 'CEILINGS'
  end

  def ceilings_hash(node)
    return nil unless node.is_a?(Prism::HashNode)

    node.elements.each_with_object({}) do |assoc, phases|
      next unless assoc.is_a?(Prism::AssocNode)

      phase = symbol_or_string(assoc.key)
      next unless phase && assoc.value.is_a?(Prism::HashNode)

      phases[phase] = ceiling_metrics(assoc.value)
    end
  end

  def ceiling_metrics(node)
    node.elements.each_with_object({}) do |assoc, metrics|
      next unless assoc.is_a?(Prism::AssocNode)

      metric = symbol_or_string(assoc.key)
      value = numeric_value(assoc.value)
      metrics[metric] = value if metric && value.is_a?(Numeric)
    end
  end

  def symbol_or_string(node)
    node.unescaped.to_sym if node.is_a?(Prism::SymbolNode) || node.is_a?(Prism::StringNode)
  end
end
