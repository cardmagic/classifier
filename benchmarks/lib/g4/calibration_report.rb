module G4
  # The Markdown "Calibration" section of a dataset, written only when the
  # run used --calibration. Values are shown to four decimals; the JSON
  # file keeps full precision.
  module CalibrationReport
    module_function

    NOTES = [
      'Computed once on the held-out test set, from the same trained models as the test table. Confidence is ' \
      'the probability of the predicted label. ECE uses 10 equal-width confidence bins.',
      'Probabilities: bayes is the softmax of `Bayes#classifications`; logistic_regression is ' \
      "`LogisticRegression#probabilities`; lsi is each label's share of `LSI#vote` (cutoff 0.30). " \
      'The LSI vote share is not a model probability.',
      'Brier is the multiclass score over all labels (0 to 2). With two labels, as in SMS, it is twice the usual ' \
      'binary Brier score.',
      'No probability counts rows left out of N, ECE, Brier, and the bins (LSI rows whose votes sum to zero); ' \
      'accuracy still counts them wrong. Top label not arg-max counts rows whose predicted label does not have ' \
      'the highest probability.',
      '`knn` is not in this harness; its calibration is not reported.'
    ].freeze
    SUMMARY_HEAD = ['| Algorithm | N | No probability | Top label not arg-max | ECE | Brier |',
                    '| --- | --- | --- | --- | --- | --- |'].freeze
    BIN_HEAD = ['| Confidence bin | Count | Mean confidence | Accuracy |', '| --- | --- | --- | --- |'].freeze

    def section(dataset)
      results = dataset[:results]
      return [] unless results.any? { |result| result[:test].key?(:calibration) }

      lines = ['', '### Calibration (held-out test set)', ''] + NOTES.map { |note| "- #{note}" } + [''] + SUMMARY_HEAD
      lines.concat(results.map { |result| summary_row(result[:algorithm], result[:test][:calibration]) })
      results.each_with_object(lines) { |result, all| all.concat(reliability(result[:algorithm], result[:test][:calibration])) }
    end

    def summary_row(algorithm, calibration)
      return "| #{algorithm} | not reported |  |  |  |  |" unless calibration

      cells = [algorithm] + calibration.values_at(:n, :no_probability, :top_label_not_argmax) +
              calibration.values_at(:ece, :brier).map { |value| decimal(value) }
      "| #{cells.join(' | ')} |"
    end

    def reliability(algorithm, calibration)
      return [] unless calibration

      rows = calibration[:reliability].map do |bin|
        "| #{bin_range(bin)} | #{bin[:count]} | #{decimal(bin[:mean_confidence])} | #{decimal(bin[:accuracy])} |"
      end
      ['', "#{algorithm} reliability:", ''] + BIN_HEAD + rows
    end

    def bin_range(bin)
      "[#{format('%.1f', bin[:lower])}, #{format('%.1f', bin[:upper])}#{bin[:upper] >= 1.0 ? ']' : ')'}"
    end

    def decimal(value)
      value.nil? ? '' : format('%.4f', value)
    end
  end
end
