require_relative 'test_helper'

# Mode checks for the classify_batch tests.
module ClassifyBatchModes
  # The mode a batch takes on this Ruby: serial where the parallel path is
  # unavailable, and hybrid instead of full below Ruby 4.0.
  def expected_mode(mode)
    return :serial unless Classifier::ParallelBatch.available?
    return :hybrid if mode == :full && !Classifier::ParallelBatch.full_parallel_supported?

    mode
  end

  # Calls the block with +calls+ recording the arguments of every call to
  # the singleton method +name+ of +owner+.
  def spying_on(owner, name, calls)
    singleton = owner.singleton_class
    original = :"spied_#{name}"
    singleton.alias_method(original, name)
    singleton.remove_method(name)
    singleton.define_method(name) do |*args|
      calls << args
      send(original, *args)
    end
    yield
  ensure
    singleton.remove_method(name)
    singleton.alias_method(name, original)
    singleton.remove_method(original)
  end

  # Asserts a parallel batch of +model+ ran hybrid and matched classify,
  # and that no tokenizer reached a worker and no probe Ractor started.
  def assert_hybrid_without_worker_tokenizer(model, texts)
    runs = []
    probes = []
    labels = nil
    spying_on(Classifier::ParallelBatch::Workers, :run, runs) do
      spying_on(Classifier::ParallelBatch, :probe_matches?, probes) do
        labels = model.classify_batch(texts, parallel: true, workers: 2)
      end
    end

    assert_equal texts.map { |text| model.classify(text) }, labels
    assert_equal :hybrid, Classifier::ParallelBatch.last_mode
    assert_equal 1, runs.size
    assert_nil runs.first[4], 'a tokenizer was handed to a worker'
    assert_empty probes, 'a probe ran'
  end
end

# Shared fixtures for the classify_batch tests of Bayes and LogisticRegression.
module ClassifyBatchHelper
  include ClassifyBatchModes

  # The test tokenizers that can run inside Ractors on any Ruby avoid Regexp
  # on purpose. With a Regexp (String#scan or String#sub!) in a worker, this
  # suite segfaulted intermittently on Ruby 3.3.14, 3.4.7 and 3.4.13 (about
  # one run in three) and never on 4.0.10. So the library runs tokenizers in
  # workers on Ruby 4.0 and newer only, and RegexpTokenizer is used only
  # there (see the PR for the measurements).
  # A frozen, Ractor-shareable tokenizer that does not stem, so it runs in
  # Ractors and classify_batch takes the full-parallel path.
  class ShareableTokenizer
    include Classifier::Tokenizer

    # Frozen when built, so a copy loaded from JSON is shareable too.
    def initialize
      freeze
    end

    def tokenize(text)
      text.downcase.split
    end
  end

  # Shareable and uses Regexp, which Ruby 3.3 and 3.4 can crash on in a
  # Ractor. It only ever runs in a worker on Ruby 4.0 and newer, so it
  # exercises the full-parallel path there and the hybrid path below 4.0.
  class RegexpTokenizer
    include Classifier::Tokenizer

    def initialize
      freeze
    end

    def tokenize(text)
      text.downcase.scan(/[[:alnum:]]+/)
    end
  end

  # Not shareable (its unfrozen separator), so classify_batch takes the
  # hybrid path: the caller tokenizes and the workers score.
  class MutableTokenizer
    include Classifier::Tokenizer

    def initialize
      @separator = +' '
    end

    def tokenize(text)
      text.downcase.split(@separator)
    end
  end

  # Shareable, but it raises on one text. Run in a Ractor, the worker fails
  # and the batch reruns serially, raising in the caller.
  class FailingTokenizer
    include Classifier::Tokenizer

    def tokenize(text)
      raise ArgumentError, 'boom text' if text == 'boom'

      text.downcase.split
    end
  end

  # Shareable, but it removes the first word from its argument. Probing must
  # not change the texts that are then classified.
  class MutatingTokenizer
    include Classifier::Tokenizer

    def initialize
      freeze
    end

    def tokenize(text)
      text.replace(text.split.drop(1).join(' '))
      text.downcase.split
    end
  end

  # Holds a native Classifier::Linalg object, which workers must never touch.
  class LinalgTokenizer
    include Classifier::Tokenizer

    def initialize
      @vector = Classifier::Linalg::Vector.alloc(2)
    end

    def tokenize(text)
      text.downcase.split
    end
  end

  SHAREABLE = Ractor.make_shareable(ShareableTokenizer.new)
  REGEXP_SHAREABLE = Ractor.make_shareable(RegexpTokenizer.new)
  MUTATING = Ractor.make_shareable(MutatingTokenizer.new)
  FAILING = Ractor.make_shareable(FailingTokenizer.new)

  TOPICS = {
    sports: %w[goal team score match coach league player season win ball],
    tech: %w[code server ruby compile kernel network cloud chip data byte],
    food: %w[pasta bread cheese sauce oven recipe spice soup bake fruit]
  }.freeze
  SHARED = %w[the great today new running played cooking café naïve über 東京 データ].freeze
  WORKER_COUNTS = [1, 2, 4].freeze

  module_function

  # Training texts: +per_topic+ generated documents for each topic.
  def training(per_topic: 60, seed: 11)
    rng = Random.new(seed)
    TOPICS.to_h { |topic, words| [topic, Array.new(per_topic) { document(rng, words) }] }
  end

  # At least 1,000 texts, including the empty string, text with no known
  # words, non-ASCII text, and texts on which categories tie.
  def batch(size: 1_000, seed: 237)
    rng = Random.new(seed)
    words = TOPICS.values.flatten
    special = ['', 'zzqx qqzz xxyy', '東京 データ café', 'naïve über', 'goal code pasta', '!!! ???', 'the the the']
    texts = special + Array.new(size - special.size) do |i|
      case i % 10
      when 0 then "unknownword#{i} other#{i}"
      when 1 then ''
      else document(rng, words)
      end
    end
    texts.freeze
  end

  def document(rng, words)
    Array.new(rng.rand(0..12)) { rng.rand < 0.8 ? words.sample(random: rng) : SHARED.sample(random: rng) }.join(' ')
  end

  # Replaces a ParallelBatch seam (ruby_version or ractor_api) for the block.
  def with_seam(name, value)
    seams = Classifier::ParallelBatch.singleton_class
    original = :"original_#{name}"
    seams.alias_method(original, name)
    seams.remove_method(name)
    seams.define_method(name) { value }
    yield
  ensure
    seams.remove_method(name)
    seams.alias_method(name, original)
    seams.remove_method(original)
  end

  # Waits for Ractors that finished to be reaped, then asserts the count.
  def assert_ractor_count(expected)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    sleep 0.01 while Ractor.count != expected && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

    assert_equal expected, Ractor.count, 'a Ractor was left running'
  end

  # Asserts classify_batch(parallel: true) returns the serial labels for
  # each worker count, through the expected mode (serial on a Ruby the
  # parallel path does not support, such as 3.2).
  def assert_batch_matches(model, texts, mode)
    mode = expected_mode(mode)
    expected = texts.map { |text| model.classify(text) }
    WORKER_COUNTS.each do |workers|
      assert_equal expected, model.classify_batch(texts, parallel: true, workers: workers), "workers: #{workers}"
      assert_equal mode, Classifier::ParallelBatch.last_mode, "workers: #{workers}"
    end
    expected
  end

  # Asserts a tokenizer that modifies its argument gets the same labels in
  # a parallel batch as classify, one call per original text.
  def assert_mutating_tokenizer_matches(model)
    texts = batch.map(&:dup)
    expected = texts.map { |text| model.classify(text.dup) }

    assert_equal expected, model.classify_batch(texts, parallel: true, workers: 2)
    assert_equal expected_mode(:full), Classifier::ParallelBatch.last_mode
  end

  # Asserts the batch ran serially and still matches classify.
  def assert_serial_batch(model, texts)
    assert_equal texts.map { |text| model.classify(text) }, model.classify_batch(texts, parallel: true, workers: 2)
    assert_equal :serial, Classifier::ParallelBatch.last_mode
  end

  def linalg?
    defined?(Classifier::Linalg::Vector) ? true : false
  end
end
