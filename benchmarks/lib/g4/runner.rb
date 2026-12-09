require_relative 'calibration'
require_relative 'metrics'
require_relative 'models'
require_relative 'peak_memory'
require_relative 'split'

module G4
  # Trains each algorithm on a training set, then touches the held-out
  # test set exactly once per reported run. Nothing is scored on rows
  # the model was trained on.
  class Runner
    # +model_options+ are extra constructor keywords for every model (the
    # tokenizer: from --tokenizer); empty by default. +calibration+ (the
    # Calibration module, from --calibration) scores the held-out test
    # probabilities; nil leaves the results as they were.
    def initialize(seed:, lsi_train_cap:, cv_folds:, peak_memory: PeakMemory.new, models: Models::ALL, # rubocop:disable Metrics/ParameterLists
                   model_options: {}, calibration: nil)
      @seed = seed
      @lsi_train_cap = lsi_train_cap
      @cv_folds = cv_folds
      @peak_memory = peak_memory
      @models = models
      @model_options = model_options
      @calibration = calibration
    end

    # Returns one result hash per algorithm for the dataset.
    def run(dataset, algorithms, cross_validate: false)
      labels = dataset[:train].map(&:first).uniq.sort
      algorithms.map do |name|
        warn "#{dataset[:name]} / #{name}: train #{dataset[:train].size}, test #{dataset[:test].size}"
        test = evaluate(name, labels, dataset[:train], dataset[:test]) do |model, predicted|
          calibrate(model, labels, dataset[:test], predicted)
        end
        result = { algorithm: name, test: test }
        result[:cross_validation] = cross_validate(name, labels, dataset[:train]) if cross_validate
        result
      end
    end

    # Times build_index on growing stratified samples of the training rows.
    def lsi_scaling(train, sizes)
      sizes.map do |size|
        rows = Split.stratified_sample(train, size: size, seed: @seed)
        model = Models::LSI.new(nil, @seed, **@model_options)
        warn "LSI scaling: #{rows.size} documents"
        { documents: rows.size, train_seconds: timed { model.train(rows) } }
      end
    end

    private

    # The block, when given, gets the trained model and its predictions
    # after scoring, and returns extra keys for the result.
    def evaluate(name, labels, train, test)
      train = capped(name, train)
      model = @models.fetch(name).new(labels, @seed, **@model_options)
      memory = nil
      train_seconds = timed { memory = @peak_memory.measure { model.train(train) } }
      predicted = nil
      predict_seconds = timed { predicted = test.map { |_, text| model.predict(text) } }
      scores = Metrics.score(test.map(&:first), predicted, labels).merge(
        train_size: train.size, test_size: test.size, train_seconds: train_seconds,
        predict_seconds_per_item: predict_seconds / test.size, **memory
      )
      block_given? ? scores.merge(yield(model, predicted)) : scores
    end

    # Probabilities come from a second pass over the test rows, outside
    # the prediction timing. A model without predict_proba reports nil.
    def calibrate(model, labels, test, predicted)
      return {} unless @calibration
      return { calibration: nil } unless model.respond_to?(:predict_proba)

      probabilities = test.map { |_, text| model.predict_proba(text) }
      { calibration: @calibration.score(test.map(&:first), predicted, probabilities, labels) }
    end

    # Cross-validation inside the training portion only; the test split
    # is never part of any fold.
    def cross_validate(name, labels, train)
      folds = Split.stratified_folds(train, folds: @cv_folds, seed: @seed)
      runs = folds.map.with_index(1) do |(fold_train, fold_validation), k|
        warn "  fold #{k}/#{@cv_folds}"
        evaluate(name, labels, fold_train, fold_validation)
      end
      { folds: @cv_folds, accuracy: Metrics.mean_sd(runs.map { |r| r[:accuracy] }),
        macro_f1: Metrics.mean_sd(runs.map { |r| r[:macro_f1] }),
        per_class_f1: labels.to_h { |l| [l, Metrics.mean_sd(runs.map { |r| r[:per_class][l][:f1] })] },
        train_size: runs.map { |r| r[:train_size] } }
    end

    def capped(name, rows)
      return rows unless name == 'lsi' && @lsi_train_cap

      Split.stratified_sample(rows, size: @lsi_train_cap, seed: @seed)
    end

    def timed
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    end
  end
end
