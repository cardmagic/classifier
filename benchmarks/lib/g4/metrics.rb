module G4
  # Scores predictions against gold labels. A nil prediction (the model
  # returned no category) counts as wrong for every class.
  module Metrics
    module_function

    def score(gold, predicted, labels)
      matrix = confusion(gold, predicted, labels)
      per_class = labels.to_h { |label| [label, class_scores(matrix, label, labels)] }
      { accuracy: gold.zip(predicted).count { |g, p| g == p }.fdiv(gold.size),
        macro_f1: per_class.values.sum { |s| s[:f1] } / labels.size,
        per_class: per_class,
        confusion: matrix,
        unclassified: predicted.count(&:nil?) }
    end

    # matrix[gold][predicted] = count; nil predictions land in "(none)".
    def confusion(gold, predicted, labels)
      matrix = labels.to_h { |g| [g, (labels + ['(none)']).to_h { |p| [p, 0] }] }
      gold.zip(predicted).each { |g, p| matrix[g][p.nil? ? '(none)' : p] += 1 }
      matrix
    end

    def class_scores(matrix, label, labels)
      true_pos = matrix[label][label]
      predicted_pos = labels.sum { |g| matrix[g][label] }
      actual_pos = matrix[label].values.sum
      precision = predicted_pos.zero? ? 0.0 : true_pos.fdiv(predicted_pos)
      recall = actual_pos.zero? ? 0.0 : true_pos.fdiv(actual_pos)
      f1 = (precision + recall).positive? ? 2 * precision * recall / (precision + recall) : 0.0
      { precision: precision, recall: recall, f1: f1, support: actual_pos }
    end

    def mean_sd(values)
      mean = values.sum / values.size
      variance = values.sum { |v| (v - mean)**2 } / (values.size - 1)
      { mean: mean, sd: Math.sqrt(variance), values: values }
    end
  end
end
