# rbs_inline: enabled

module Classifier
  # Stratified k-fold cross-validation for any classifier that responds to
  # classify(text). See docs/evaluation.md.
  #
  #   result = Classifier::Evaluation.cross_validate(examples, folds: 5, seed: 42) do |train_rows|
  #     bayes = Classifier::Bayes.new(:spam, :ham)
  #     train_rows.each { |label, text| bayes.train(label, text) }
  #     bayes
  #   end
  #   result.accuracy # => { mean: 0.97, sd: 0.01, values: [...] }
  module Evaluation
    # The scores of one validation fold. +index+ starts at 0.
    class Fold
      # @rbs @index: Integer
      # @rbs @validation_size: Integer
      # @rbs @accuracy: Float
      # @rbs @macro_f1: Float
      # @rbs @per_class_f1: Hash[untyped, Float]

      attr_reader :index #: Integer
      attr_reader :validation_size #: Integer
      attr_reader :accuracy #: Float
      attr_reader :macro_f1 #: Float
      attr_reader :per_class_f1 #: Hash[untyped, Float]

      # @rbs (index: Integer, validation_size: Integer, accuracy: Float, macro_f1: Float,
      #       per_class_f1: Hash[untyped, Float]) -> void
      def initialize(index:, validation_size:, accuracy:, macro_f1:, per_class_f1:)
        @index = index
        @validation_size = validation_size
        @accuracy = accuracy
        @macro_f1 = macro_f1
        @per_class_f1 = per_class_f1.freeze
        freeze
      end
    end

    # The scores of every fold, and their mean, sample standard deviation,
    # and values.
    class Result
      # @rbs @folds: Array[Fold]
      # @rbs @accuracy: { mean: Float, sd: Float, values: Array[Float] }
      # @rbs @macro_f1: { mean: Float, sd: Float, values: Array[Float] }
      # @rbs @per_class_f1: Hash[untyped, { mean: Float, sd: Float, values: Array[Float] }]
      # @rbs @seed: Integer
      # @rbs @fold_count: Integer

      attr_reader :folds #: Array[Fold]
      attr_reader :accuracy #: { mean: Float, sd: Float, values: Array[Float] }
      attr_reader :macro_f1 #: { mean: Float, sd: Float, values: Array[Float] }
      attr_reader :per_class_f1 #: Hash[untyped, { mean: Float, sd: Float, values: Array[Float] }]
      attr_reader :seed #: Integer
      attr_reader :fold_count #: Integer

      # @rbs (folds: Array[Fold], accuracy: { mean: Float, sd: Float, values: Array[Float] },
      #       macro_f1: { mean: Float, sd: Float, values: Array[Float] },
      #       per_class_f1: Hash[untyped, { mean: Float, sd: Float, values: Array[Float] }], seed: Integer) -> void
      def initialize(folds:, accuracy:, macro_f1:, per_class_f1:, seed:)
        @folds = folds.freeze
        @accuracy = accuracy
        @macro_f1 = macro_f1
        @per_class_f1 = per_class_f1.freeze
        @seed = seed
        @fold_count = folds.size
        freeze
      end
    end

    class << self
      # Splits +examples+ (an Array of [label, text] pairs) into +folds+
      # stratified folds, and scores each validation fold. The block gets
      # the training rows of one fold and returns a fresh, trained object
      # that responds to classify(text).
      # @rbs (Array[[untyped, String]], folds: Integer, seed: Integer) { (Array[[untyped, String]]) -> untyped } -> Result
      def cross_validate(examples, folds:, seed:)
        validate_examples!(examples, folds)
        distinct_labels = examples.map(&:first).uniq
        names = category_names(distinct_labels)
        labels = sorted_labels(distinct_labels)
        scored = stratified_folds(examples, labels, folds, seed).each_with_index.map do |(train_rows, validation_rows), index|
          score(index, yield(train_rows), validation_rows, labels, names)
        end
        per_class_f1 = labels.to_h do |label|
          values = scored.map { |fold| fold.per_class_f1.fetch(label) }
          [label, summary(values)] #: [untyped, { mean: Float, sd: Float, values: Array[Float] }]
        end
        Result.new(folds: scored, accuracy: summary(scored.map(&:accuracy)), macro_f1: summary(scored.map(&:macro_f1)),
                   per_class_f1: per_class_f1, seed: seed)
      end

      private

      # @rbs (Array[Float]) -> { mean: Float, sd: Float, values: Array[Float] }
      def summary(values)
        mean = values.sum / values.size
        variance = values.sum { |value| (value - mean)**2 } / (values.size - 1)
        spread = { mean: mean, sd: Math.sqrt(variance), values: values.freeze } #: { mean: Float, sd: Float, values: Array[Float] }
        spread.freeze
      end

      # @rbs (Array[[untyped, String]], untyped) -> void
      def validate_examples!(examples, folds)
        raise ArgumentError, 'examples must not be empty' if examples.empty?
        raise ArgumentError, 'examples must not have a nil gold label' if examples.any? { |label, _| label.nil? }
        raise ArgumentError, "folds must be an Integer, got #{folds.inspect}" unless folds.is_a?(Integer)
        raise ArgumentError, "folds must be at least 2, got #{folds}" if folds < 2
        raise ArgumentError, "folds (#{folds}) exceeds the example count (#{examples.size})" if folds > examples.size

        largest = examples.map(&:first).tally.values.max.to_i
        return if folds <= largest

        raise ArgumentError, "folds (#{folds}) exceeds the largest label count (#{largest}), so a validation fold is empty"
      end

      # @rbs (Array[untyped]) -> Hash[String, untyped]
      def category_names(labels)
        names = {} #: Hash[String, untyped]
        labels.group_by { |label| label.prepare_category_name.to_s }.each do |name, group|
          raise ArgumentError, "labels #{group.map(&:inspect).join(', ')} have the same category name #{name.inspect}" if group.size > 1

          label = group.first
          names[label.to_s] = label
          names[name] = label
        end
        names
      end

      # @rbs (Array[untyped]) -> Array[untyped]
      def sorted_labels(labels)
        labels.sort
      rescue ArgumentError
        labels.sort_by(&:to_s)
      end

      # @rbs (Array[[untyped, String]], Array[untyped], Integer, Integer) -> Array[[Array[[untyped, String]], Array[[untyped, String]]]]
      def stratified_folds(examples, labels, folds, seed)
        random = Random.new(seed)
        groups = examples.group_by(&:first)
        assignment = Array.new(folds) { [] } #: Array[Array[[untyped, String]]]
        labels.each do |label|
          groups.fetch(label).shuffle(random: random).each_with_index { |row, i| assignment.fetch(i % folds) << row }
        end
        Array.new(folds) do |k|
          [assignment.reject.with_index { |_, i| i == k }.flatten(1), assignment.fetch(k)]
        end
      end

      # @rbs (Integer, untyped, Array[[untyped, String]], Array[untyped], Hash[String, untyped]) -> Fold
      def score(index, model, validation_rows, labels, names)
        gold = validation_rows.map(&:first)
        predicted = validation_rows.map { |_, text| gold_label(model.classify(text), names) }
        per_class_f1 = labels.to_h do |label|
          [label, f1(gold, predicted, label)] #: [untyped, Float]
        end
        Fold.new(index: index, validation_size: validation_rows.size,
                 accuracy: gold.zip(predicted).count { |g, p| g == p }.fdiv(gold.size),
                 macro_f1: per_class_f1.values.sum / labels.size, per_class_f1: per_class_f1)
      end

      # @rbs (untyped, Hash[String, untyped]) -> untyped
      def gold_label(prediction, names)
        return nil if prediction.nil?

        names[prediction.to_s]
      end

      # @rbs (Array[untyped], Array[untyped], untyped) -> Float
      def f1(gold, predicted, label)
        pairs = gold.zip(predicted)
        true_pos = pairs.count { |g, p| g == label && p == label }
        predicted_pos = predicted.count(label)
        actual_pos = gold.count(label)
        precision = predicted_pos.zero? ? 0.0 : true_pos.fdiv(predicted_pos)
        recall = actual_pos.zero? ? 0.0 : true_pos.fdiv(actual_pos)
        (precision + recall).positive? ? 2 * precision * recall / (precision + recall) : 0.0
      end
    end
  end
end
