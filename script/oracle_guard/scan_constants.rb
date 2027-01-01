# frozen_string_literal: true

module OracleGuard
  module_function

  def collect_constant(scan, node)
    name = node.name.to_s
    value_node = unwrap_freeze(node.value)
    if CASE_CONSTANTS.include?(name)
      number = numeric_value(value_node)
      scan[:case_constants][name] = number if number.is_a?(Integer)
    end
    scan[:proof_expectations] = string_array(value_node) if name == 'PROOF_EXPECTATIONS'
    scan[:proof_files] = string_array(value_node) if name == 'PROOF_FILES' && value_node.is_a?(Prism::ArrayNode)
    scan[:inventory_proofs] = inventory_proofs(value_node) if name == 'PROOF_FILES' && value_node.is_a?(Prism::HashNode)
    scan[:ceilings] = ceilings_hash(value_node) if name == 'CEILINGS'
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
