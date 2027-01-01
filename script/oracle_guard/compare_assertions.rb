# frozen_string_literal: true

module OracleGuard
  module_function

  def compare_assertions(path, base, head)
    head_counts = assertion_counts(head)
    assertion_counts(base).filter_map do |key, count|
      next if head_counts.fetch(key, 0) >= count

      method_name, assertion = key
      Finding.new(path: path, message: "#{assertion} in #{method_name} was removed or weakened")
    end
  end

  def assertion_counts(scan)
    scan[:assertions].each_with_object(Hash.new(0)) do |assertion, counts|
      counts[[assertion[:method], assertion[:name]]] += 1
    end
  end
end
