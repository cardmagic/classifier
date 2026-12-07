module G4
  # Report-only calibration of the held-out test predictions: how closely
  # the probability of the predicted label matches how often it is right.
  # A row's probabilities are a { label => Float } hash over every dataset
  # label, or nil when the model has none for that row.
  module Calibration
    module_function

    BINS = 10

    # +top_labels+ are the labels predict returned, so a row is correct
    # exactly when the accuracy numbers count it correct.
    def score(gold, top_labels, probabilities, labels)
      rows = gold.zip(top_labels, probabilities).select { |_, _, p| p }
      { bins: BINS, n: rows.size, no_probability: probabilities.size - rows.size,
        top_label_not_argmax: rows.count { |_, top, p| p[top] < p.values.max },
        ece: ece(rows), brier: brier(rows, labels), reliability: reliability(rows) }
    end

    def bin_index(confidence)
      [(confidence * BINS).floor, BINS - 1].min
    end

    def reliability(rows)
      groups = rows.group_by { |_, top, p| bin_index(p[top]) }
      Array.new(BINS) do |bin|
        members = groups.fetch(bin, [])
        { lower: bin.fdiv(BINS), upper: (bin + 1).fdiv(BINS), count: members.size,
          mean_confidence: mean(members.map { |_, top, p| p[top] }),
          accuracy: mean(members.map { |gold, top, _| gold == top ? 1.0 : 0.0 }) }
      end
    end

    def ece(rows)
      return nil if rows.empty?

      reliability(rows).reject { |bin| bin[:count].zero? }
                       .sum { |bin| bin[:count].fdiv(rows.size) * (bin[:accuracy] - bin[:mean_confidence]).abs }
    end

    # Multiclass Brier score over every label: 0 to 2.
    def brier(rows, labels)
      return nil if rows.empty?

      rows.sum { |gold, _, p| labels.sum { |label| (p.fetch(label) - (label == gold ? 1.0 : 0.0))**2 } } / rows.size
    end

    # Bayes log scores to probabilities, as the CLI's -p option does.
    def softmax(scores)
      max = scores.values.max
      exps = scores.transform_values { |score| Math.exp(score - max) }
      total = exps.values.sum
      exps.transform_values { |value| value / total }
    end

    # LSI votes to each label's share of the total, or nil with no votes.
    def vote_share(votes, labels)
      total = votes.values.sum
      return nil unless total.positive?

      labels.to_h { |label| [label, votes.fetch(label, 0.0) / total] }
    end

    def mean(values)
      values.empty? ? nil : values.sum / values.size
    end
  end
end
