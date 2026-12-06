require 'minitest/autorun'
require_relative '../../benchmarks/lib/g4/runner'

class RunnerTest < Minitest::Test
  class FirstLabelModel
    def initialize(labels, _seed)
      @label = labels.first
    end

    def train(_rows); end

    def predict(_text)
      @label
    end
  end

  class OptionsModel < FirstLabelModel
    class << self
      attr_accessor :received
    end

    def initialize(labels, seed, **options)
      super(labels, seed)
      self.class.received = options
    end
  end

  class FixedPeakMemory
    attr_reader :measured

    def measure
      yield
      @measured = true
      { start_rss_bytes: 100, peak_rss_bytes: 900, peak_rss_since: 'training_start' }
    end
  end

  def test_records_peak_memory_for_training_in_the_test_result
    peak_memory = FixedPeakMemory.new
    runner = G4::Runner.new(seed: 42, lsi_train_cap: nil, cv_folds: 2, peak_memory: peak_memory,
                            models: { 'first_label' => FirstLabelModel })
    dataset = { name: 'tiny', train: [%w[a x], %w[b y]], test: [%w[a x], %w[b y]] }

    result = nil
    capture_io { result = runner.run(dataset, ['first_label']).first }

    assert peak_memory.measured
    assert_equal 100, result[:test][:start_rss_bytes]
    assert_equal 900, result[:test][:peak_rss_bytes]
    assert_equal 'training_start', result[:test][:peak_rss_since]
    assert_in_delta 0.5, result[:test][:accuracy]
  end

  def test_passes_model_options_to_every_model
    runner = G4::Runner.new(seed: 42, lsi_train_cap: nil, cv_folds: 2, peak_memory: FixedPeakMemory.new,
                            models: { 'opts' => OptionsModel }, model_options: { tokenizer: :marker })
    capture_io { runner.run({ name: 'tiny', train: [%w[a x], %w[b y]], test: [%w[a x]] }, ['opts']) }

    assert_equal({ tokenizer: :marker }, OptionsModel.received)
  end

  def test_passes_no_keywords_by_default
    runner = G4::Runner.new(seed: 42, lsi_train_cap: nil, cv_folds: 2, peak_memory: FixedPeakMemory.new,
                            models: { 'opts' => OptionsModel })
    capture_io { runner.run({ name: 'tiny', train: [%w[a x], %w[b y]], test: [%w[a x]] }, ['opts']) }

    assert_empty OptionsModel.received
  end
end
