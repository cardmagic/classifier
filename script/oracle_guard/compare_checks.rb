# frozen_string_literal: true

module OracleGuard
  module_function

  def compare_skips(path, base, head)
    return [] unless head[:skip_calls] > base[:skip_calls]

    [Finding.new(path: path, message: "skip/omit calls increased from #{base[:skip_calls]} to #{head[:skip_calls]}")]
  end

  def compare_case_counts(path, base, head)
    findings = CASE_CONSTANTS.flat_map do |name|
      lowered_value_findings(path, name, base[:case_constants][name], head[:case_constants][name])
    end
    base[:env_defaults].each do |env_name, base_value|
      findings.concat(lowered_value_findings(path, "#{env_name} default", base_value, head[:env_defaults][env_name]))
    end
    if base[:cases_floor_max] && !head[:cases_floor_max]
      findings << Finding.new(path: path, message: 'property case floor no longer uses max')
    end
    findings
  end

  def lowered_value_findings(path, name, base_value, head_value)
    return [] if base_value.nil?
    return [Finding.new(path: path, message: "#{name} was removed")] if head_value.nil?
    return [Finding.new(path: path, message: "#{name} lowered from #{base_value} to #{head_value}")] if head_value < base_value

    []
  end

  def compare_iteration_counts(path, base, head)
    base[:times_counts].tally.filter_map do |count, needed|
      available = head[:times_counts].count { |value| value >= count }
      Finding.new(path: path, message: "fewer loops run #{count} iterations") if available < needed
    end
  end

  def compare_generators(path, base, head)
    findings = base[:numeric_ranges].filter_map do |min, max|
      covered = head[:numeric_ranges].any? { |head_min, head_max| head_min <= min && head_max >= max }
      Finding.new(path: path, message: "generated range #{min}..#{max} was narrowed or removed") unless covered
    end
    if head[:range_calls] < base[:range_calls]
      findings << Finding.new(path: path,
                              message: "range generator calls decreased from #{base[:range_calls]} to #{head[:range_calls]}")
    end
    findings
  end

  def compare_tolerances_and_bounds(path, base, head)
    base[:comparisons].filter_map do |comparison|
      match = head[:comparisons].find { |candidate| candidate[:key] == comparison[:key] }
      if match.nil?
        Finding.new(path: path, message: "bound or tolerance check #{comparison[:source]} was removed or rewritten")
      elsif loosened_comparison?(comparison, match)
        Finding.new(path: path, message: "bound or tolerance loosened: #{comparison[:source]} -> #{match[:source]}")
      end
    end
  end

  def loosened_comparison?(base, head)
    return true if base[:numbers].size != head[:numbers].size

    base[:numbers].zip(head[:numbers]).any? do |base_number, head_number|
      loosened_number?(base[:op], base_number, head_number, base[:rhs_numeric])
    end
  end

  def loosened_number?(operator, base_number, head_number, rhs_numeric)
    return false if base_number == head_number

    tolerance = small_float?(base_number) || small_float?(head_number)
    case operator
    when :<=, :<, :assert_in_delta, :assert_in_epsilon, :refute_in_delta, :refute_in_epsilon
      head_number > base_number
    when :>=, :>
      tolerance ? head_number > base_number : head_number < base_number
    when :==
      tolerance ? head_number > base_number : false
    else
      rhs_numeric && head_number > base_number
    end
  end
end
