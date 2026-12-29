require_relative '../test_helper'
require 'rantly'

# Runtime-contract and property-based coverage for whole-model count invariants,
# Bayes log-probability scores, and logistic-regression probability/logit scores.
class CountAndScoreContractsTest < Minitest::Test
  DEFAULT_CASES = 50
  CASES = [Integer(ENV.fetch('CONTRACT_PROPERTY_CASES', DEFAULT_CASES)), DEFAULT_CASES].max
  DEFAULT_SEED = 20_261_229
  BASE_SEED = Integer(ENV.fetch('CONTRACT_PROPERTY_SEED', DEFAULT_SEED))
  CATEGORIES = %i[Spam Ham Updates].freeze
  COUNT_OPERATIONS = %i[train train_batch untrain].freeze
  WORD_POOL = %w[
    apple apply banana buy cheap deal free hello meeting now offer
    project schedule update work café naïve résumé 東京 日本語 привет
  ].freeze
  LR_CATEGORIES = %i[Alpha Beta Gamma].freeze
  LR_SIGNAL_WORDS = {
    Alpha: %w[alpha apple apply],
    Beta: %w[beta banana build],
    Gamma: %w[gamma grape grow]
  }.freeze

  def setup
    skip 'Trustmark is disabled in this process' unless trustmark_enabled?
  end

  def test_checker_runtime_contracts_raise_on_invalid_counts
    checker = contract_checker

    assert_contract_rejections(checker, :check_bayes_counts)
  end

  def test_checker_reports_legacy_count_validity_without_raising
    checker = contract_checker

    assert checker.bayes_counts_valid?(valid_bayes_counts_state)
    refute checker.bayes_counts_valid?(valid_bayes_counts_state.merge(total_words: 99))
  end

  def test_checker_runtime_contracts_raise_on_invalid_bayes_scores
    checker = contract_checker

    assert_contract_rejections(checker, :check_bayes_scores)
  end

  def test_checker_runtime_contracts_raise_on_invalid_logistic_probabilities
    checker = contract_checker

    assert_contract_rejections(checker, :check_logistic_probabilities)
  end

  def test_checker_runtime_contracts_raise_on_invalid_logistic_logits
    checker = contract_checker

    assert_contract_rejections(checker, :check_logistic_logits)
  end

  def test_public_method_return_values_are_preserved
    classifier = new_bayes
    text = 'apple banana apply'

    assert_equal text.word_hash(3), classifier.train(:Spam, text)
    assert_equal text.word_hash(3), classifier.untrain(:Spam, text)
    batch_documents = ['hello project', 'meeting schedule']
    classifier.train_batch(:Ham, batch_documents)
    removed_total = batch_documents.sum { |doc| doc.word_hash(3).values.sum }

    assert_equal removed_total, classifier.remove_category(:Ham)
  end

  def test_random_training_sequences_preserve_whole_model_counts
    CASES.times do |index|
      run_property_case('bayes count sequences', index) do |context|
        trace = []
        context.call(trace)
        classifier = new_bayes
        expected = new_expected(CATEGORIES)

        assert_whole_model_counts(classifier, expected)

        step_count = Rantly { range(4, 18) }
        step_count.times do
          operation = Rantly { choose(*COUNT_OPERATIONS) }
          category = Rantly { choose(*CATEGORIES) }
          apply_random_count_operation(classifier, expected, trace, operation, category)

          assert_whole_model_counts(classifier, expected)
        end

        apply_forced_count_coverage(classifier, expected, trace)
      end
    end
  end

  def test_train_then_untrain_restores_previous_counts
    CASES.times do |index|
      run_property_case('train/untrain reversibility', index) do |context|
        trace = []
        context.call(trace)
        classifier = new_bayes
        seed_model_texts(classifier)
        expected = expected_from_classifier(classifier)
        category = Rantly { choose(*CATEGORIES) }
        text = random_text
        trace << { category: category, text: text }

        before = numeric_counts_snapshot(classifier)
        classifier.train(category, text)

        assert_whole_model_counts(classifier, expected_after_train(expected, category, text))
        classifier.untrain(category, text)
        after = numeric_counts_snapshot(classifier)

        assert_equal before, after, "train/untrain must restore counts for #{trace.inspect}"
      end
    end
  end

  def test_train_documents_then_untrain_in_reverse_restores_initial_counts
    CASES.times do |index|
      run_property_case('reverse untrain reversibility', index) do |context|
        trace = []
        context.call(trace)
        classifier = new_bayes
        seed_model_texts(classifier)
        expected = expected_from_classifier(classifier)
        before = numeric_counts_snapshot(classifier)
        category = Rantly { choose(*CATEGORIES) }
        document_count = Rantly { range(2, 5) }
        documents = Array.new(document_count) { random_text }
        trace << { category: category, documents: documents }
        documents.each do |text|
          classifier.train(category, text)
          expected_train(expected, category, text)
        end

        assert_whole_model_counts(classifier, expected)

        documents.reverse_each do |text|
          classifier.untrain(category, text)
          expected_untrain(expected, category, text)

          assert_whole_model_counts(classifier, expected)
        end
        after = numeric_counts_snapshot(classifier)

        assert_equal before, after, "reverse untraining must restore counts for #{trace.inspect}"
        assert_whole_model_counts(classifier, expected)
      end
    end
  end

  def test_bayes_log_probability_scores_and_packed_parity
    CASES.times do |index|
      run_property_case('bayes log probability scores', index) do |context|
        trace = []
        context.call(trace)
        classifier = Classifier::Bayes.new(*CATEGORIES, min_word_length: 3)
        train_count = Rantly { range(1, 4) }
        ham_count = Rantly { range(0, 3) }
        train_count.times do
          text = random_text
          trace << [:train, :Spam, text]
          classifier.train(:Spam, text)
        end
        if ham_count.positive?
          docs = Array.new(ham_count) { random_text }
          trace << [:train_batch, :Ham, docs]
          classifier.train_batch(:Ham, docs, batch_size: 2)
        end
        # Updates is deliberately left with zero documents.
        text = random_text
        trace << [:classify, text]
        before_clean = numeric_counts_snapshot(classifier)
        before_dirty = classifier.dirty?

        first_scores = classifier.classifications(text)

        assert_bayes_score_contract(classifier, first_scores, text)
        first_class = classifier.classify(text)

        assert_equal first_scores.values.max, first_scores[first_class]
        assert_equal before_clean, numeric_counts_snapshot(classifier)
        assert_equal before_dirty, classifier.dirty?

        repeated_scores = classifier.classifications(text)

        assert_equal first_scores, repeated_scores
        assert_bayes_score_contract(classifier, repeated_scores, text)
        assert_equal first_class, classifier.classify(text)
        assert_softmax_contract(first_scores)

        packed = classifier.packed_inference
        begin
          packed_scores = packed.classifications(text)

          assert_equal first_scores, packed_scores
          assert_equal first_class, packed.classify(text)
        ensure
          packed.close unless packed.closed?
        end
      end
    end
  end

  def test_logistic_probabilities_and_logits
    CASES.times do |index|
      run_property_case('logistic probabilities and logits', index) do |context|
        trace = []
        context.call(trace)
        model = Classifier::LogisticRegression.new(*LR_CATEGORIES)
        LR_CATEGORIES.each do |category|
          signal = Rantly { choose(*LR_SIGNAL_WORDS[category]) }
          docs = ["#{signal} #{random_text}".strip]
          Rantly { range(0, 2) }.times { docs << random_text }
          docs.each do |text|
            trace << [:train, category, text]
            model.train(category, text)
          end
        end
        model.fit
        text = random_text
        trace << [:score, text]
        trace << [:categories, model.categories]

        probabilities = model.probabilities(text)

        assert_logistic_probability_contract(model, probabilities, text)
        logits = model.classifications(text)

        assert_logistic_logit_contract(model, logits, text)

        assert_equal probabilities, model.probabilities(text)
        assert_equal logits, model.classifications(text)
      end
    end
  end

  def test_remove_category_and_add_category_keep_counts_consistent
    classifier = new_bayes
    classifier.train(:Spam, 'apple banana apply')
    classifier.train_batch(:Ham, ['hello project', 'meeting schedule'])
    expected = expected_from_classifier(classifier)

    classifier.remove_category(:Ham)
    expected = remove_expected_category(expected, :Ham)

    assert_whole_model_counts(classifier, expected)

    classifier.add_category(:Fresh)
    expected = add_expected_category(expected, :Fresh)

    assert_whole_model_counts(classifier, expected)
  end

  private

  def trustmark_enabled?
    Classifier.const_get(:Trustmark).enabled?
  end

  def contract_checker
    Classifier.const_get(:Contracts).const_get(:Checker).new
  end

  def new_bayes
    Classifier::Bayes.new(*CATEGORIES, min_word_length: 3)
  end

  def seed_model_texts(classifier)
    classifier.train(:Spam, random_text(min_tokens: 1))
    classifier.train_batch(:Ham, Array.new(2) { random_text })
  end

  def random_text(min_tokens: 0)
    Rantly do
      count = range(min_tokens, min_tokens + 4)
      array(count) { choose(*WORD_POOL) }.join(' ')
    end
  end

  def run_property_case(property, index)
    seed = BASE_SEED + index
    Kernel.srand(seed)
    context = nil
    yield ->(value) { context = value }
  rescue Minitest::Assertion, StandardError => e
    details = "#{property} failed: seed=#{seed} case=#{index} input=#{context.inspect}"
    warn details
    raise Minitest::Assertion, "#{details}: #{e.class}: #{e.message}"
  end

  def apply_random_count_operation(classifier, expected, trace, operation, category)
    case operation
    when :train
      text = random_text
      trace << [:train, category, text]
      classifier.train(category, text)
      expected_train(expected, category, text)
    when :train_batch
      docs = Array.new(Rantly { range(0, 3) }) { random_text }
      batch_size = Rantly { range(1, 2) }
      trace << [:train_batch, category, docs, batch_size]
      classifier.train_batch(category, docs, batch_size: batch_size)
      docs.each { |text| expected_train(expected, category, text) }
    when :untrain
      text = random_text
      trace << [:untrain, category, text]
      classifier.untrain(category, text)
      expected_untrain(expected, category, text)
    end
  end

  def apply_forced_count_coverage(classifier, expected, trace)
    empty_category = Rantly { choose(*CATEGORIES) }
    trace << [:train_empty, empty_category, '']
    classifier.train(empty_category, '')
    expected_train(expected, empty_category, '')

    assert_whole_model_counts(classifier, expected)

    trace << [:untrain_empty, empty_category, '']
    classifier.untrain(empty_category, '')
    expected_untrain(expected, empty_category, '')

    assert_whole_model_counts(classifier, expected)

    unicode_category = Rantly { choose(*CATEGORIES) }
    unicode_text = 'café naïve résumé 東京 日本語 привет'
    trace << [:train_unicode, unicode_category, unicode_text]
    classifier.train(unicode_category, unicode_text)
    expected_train(expected, unicode_category, unicode_text)

    assert_whole_model_counts(classifier, expected)

    repeated_category = Rantly { choose(*CATEGORIES) }
    repeated_word = Rantly { choose(*WORD_POOL) }
    repeated_text = ([repeated_word] * 3).join(' ')
    trace << [:train_repeated, repeated_category, repeated_text]
    classifier.train(repeated_category, repeated_text)
    expected_train(expected, repeated_category, repeated_text)

    assert_whole_model_counts(classifier, expected)

    over_category = Rantly { choose(*CATEGORIES) }
    over_text = random_text(min_tokens: 1)
    trace << [:over_untrain, over_category, over_text, 3]
    3.times do
      classifier.untrain(over_category, over_text)
      expected_untrain(expected, over_category, over_text)

      assert_whole_model_counts(classifier, expected)
    end
  end

  def new_expected(categories)
    {
      categories: categories.dup,
      docs: categories.to_h { |category| [category, 0] },
      words: categories.to_h { |category| [category, {}] },
      word_totals: categories.to_h { |category| [category, 0] },
      total_words: 0
    }
  end

  def expected_from_classifier(classifier)
    categories = classifier.instance_variable_get(:@categories)
    counts = classifier.instance_variable_get(:@category_counts)
    word_totals = classifier.instance_variable_get(:@category_word_count)
    total = classifier.instance_variable_get(:@total_words)
    {
      categories: categories.keys.dup,
      docs: categories.keys.to_h { |category| [category, counts.fetch(category, 0)] },
      words: categories.transform_values(&:dup),
      word_totals: categories.keys.to_h { |category| [category, word_totals.fetch(category, 0)] },
      total_words: total
    }
  end

  def expected_train(expected, category, text)
    expected[:docs][category] += 1
    text.word_hash(3).each do |word, count|
      expected[:words][category][word] ||= 0
      expected[:words][category][word] += count
      expected[:word_totals][category] += count
      expected[:total_words] += count
    end
  end

  def expected_untrain(expected, category, text)
    expected[:docs][category] -= 1 if expected[:docs][category].positive?
    text.word_hash(3).each do |word, requested|
      available = expected[:words][category][word] || 0
      removed = [available, requested].min
      remaining = available - removed
      if remaining.positive?
        expected[:words][category][word] = remaining
      else
        expected[:words][category].delete(word)
      end
      expected[:word_totals][category] -= removed
      expected[:total_words] -= removed
    end
  end

  def expected_after_train(expected, category, text)
    updated = {
      categories: expected[:categories].dup,
      docs: expected[:docs].dup,
      words: expected[:words].transform_values(&:dup),
      word_totals: expected[:word_totals].dup,
      total_words: expected[:total_words]
    }
    expected_train(updated, category, text)
    updated
  end

  def remove_expected_category(expected, category)
    {
      categories: expected[:categories] - [category],
      docs: expected[:docs].except(category),
      words: expected[:words].except(category),
      word_totals: expected[:word_totals].except(category),
      total_words: expected[:total_words] - expected[:word_totals].fetch(category, 0)
    }
  end

  def add_expected_category(expected, category)
    return expected if expected[:categories].include?(category)

    {
      categories: expected[:categories] + [category],
      docs: expected[:docs].merge(category => 0),
      words: expected[:words].merge(category => {}),
      word_totals: expected[:word_totals].merge(category => 0),
      total_words: expected[:total_words]
    }
  end

  def whole_model_state(classifier)
    {
      categories: classifier.instance_variable_get(:@categories),
      category_counts: classifier.instance_variable_get(:@category_counts),
      category_word_count: classifier.instance_variable_get(:@category_word_count),
      total_words: classifier.instance_variable_get(:@total_words)
    }
  end

  def numeric_counts_snapshot(classifier)
    state = whole_model_state(classifier)
    categories = state[:categories]
    {
      words: categories.transform_values(&:dup),
      category_counts: categories.keys.to_h { |category| [category, state[:category_counts].fetch(category, 0)] },
      category_word_count: categories.keys.to_h do |category|
        [category, state[:category_word_count].fetch(category, 0)]
      end,
      total_words: state[:total_words]
    }
  end

  def assert_whole_model_counts(classifier, expected)
    state = whole_model_state(classifier)
    categories = state[:categories]
    counts = state[:category_counts]
    word_totals = state[:category_word_count]
    total_words = state[:total_words]
    expected_categories = expected[:categories]

    assert_equal expected_categories.sort, categories.keys.sort
    assert_equal expected[:total_words], total_words
    assert(contract_checker.bayes_counts_valid?(state), 'whole-model count contract should hold')

    expected_categories.each do |category|
      words = categories[category]

      assert_equal expected[:words][category], words, "word map mismatch for #{category.inspect}"
      assert_equal expected[:docs][category], counts.fetch(category, 0), "document count mismatch for #{category.inspect}"
      assert_equal expected[:word_totals][category], word_totals.fetch(category, 0),
                   "word total mismatch for #{category.inspect}"
      assert_equal expected[:word_totals][category], words.values.sum
      assert(words.values.all? { |value| value.is_a?(Integer) && value >= 0 })
    end
    assert(counts.values.all? { |value| value.is_a?(Integer) && value >= 0 })
    assert(word_totals.values.all? { |value| value.is_a?(Integer) && value >= 0 })
    assert_equal total_words, word_totals.values.sum
  end

  def valid_bayes_counts_state
    {
      categories: { Spam: { buy: 2, now: 1 }, Ham: { hello: 1 }, Empty: {} },
      category_counts: { Spam: 2, Ham: 1 },
      category_word_count: { Spam: 3, Ham: 1, Empty: 0 },
      total_words: 4
    }
  end

  def bayes_score_state(scores: { 'Spam' => -1.5, 'Empty' => -Float::INFINITY })
    {
      categories: { Spam: { buy: 2 }, Empty: {} },
      category_counts: { Spam: 1 },
      scores: scores
    }
  end

  def logistic_probability_state(probabilities: { 'Alpha' => 0.75, 'Beta' => 0.25 })
    {
      categories: %w[Alpha Beta],
      probabilities: probabilities
    }
  end

  def logistic_logit_state(logits: { 'Alpha' => 2.5, 'Beta' => -3.0 })
    {
      categories: %w[Alpha Beta],
      logits: logits
    }
  end

  def valid_contract_states
    {
      check_bayes_counts: valid_bayes_counts_state,
      check_bayes_scores: bayes_score_state,
      check_logistic_probabilities: logistic_probability_state,
      check_logistic_logits: logistic_logit_state
    }
  end

  def invalid_contract_states
    {
      check_bayes_counts: [
        deep_dup(valid_bayes_counts_state).tap { |state| state[:categories][:Spam][:buy] = -1 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:categories][:Spam][:buy] = 1.5 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:category_counts][:Spam] = -2 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:category_counts][:Spam] = 1.5 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:category_word_count][:Spam] = -1 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:category_word_count][:Spam] = 1.5 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:total_words] = -1 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:total_words] = 1.5 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:category_word_count][:Spam] = 99 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:total_words] = 99 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:category_counts][:Unknown] = 0 },
        deep_dup(valid_bayes_counts_state).tap { |state| state[:category_word_count][:Unknown] = 0 }
      ],
      check_bayes_scores: [
        bayes_score_state(scores: { 'Spam' => 0.1, 'Empty' => -Float::INFINITY }),
        bayes_score_state(scores: { 'Spam' => Float::NAN, 'Empty' => -Float::INFINITY }),
        bayes_score_state(scores: { 'Spam' => Float::INFINITY, 'Empty' => -Float::INFINITY }),
        bayes_score_state(scores: { 'Spam' => -1.0 }),
        bayes_score_state(scores: { 'Spam' => -1.0, 'Empty' => -Float::INFINITY, 'Extra' => -1.0 }),
        bayes_score_state(scores: { 'Spam' => -Float::INFINITY, 'Empty' => -Float::INFINITY })
      ],
      check_logistic_probabilities: [
        logistic_probability_state(probabilities: { 'Alpha' => 0.75, 'Beta' => 0.2 }),
        logistic_probability_state(probabilities: { 'Alpha' => 0.75, 'Beta' => 0.250002 }),
        logistic_probability_state(probabilities: { 'Alpha' => -0.1, 'Beta' => 1.1 }),
        logistic_probability_state(probabilities: { 'Alpha' => Float::NAN, 'Beta' => 0.5 }),
        logistic_probability_state(probabilities: { 'Alpha' => Float::INFINITY, 'Beta' => 0.0 }),
        logistic_probability_state(probabilities: { 'Alpha' => 1.0 })
      ],
      check_logistic_logits: [
        logistic_logit_state(logits: { 'Alpha' => Float::NAN, 'Beta' => 0.0 }),
        logistic_logit_state(logits: { 'Alpha' => Float::INFINITY, 'Beta' => 0.0 }),
        logistic_logit_state(logits: { 'Alpha' => 1.0 }),
        logistic_logit_state(logits: { 'Alpha' => 1.0, 'Beta' => 2.0, 'Extra' => 3.0 }),
        logistic_logit_state(logits: { 'Alpha' => 'not numeric', 'Beta' => 0.0 })
      ]
    }
  end

  def assert_contract_rejections(checker, method_name)
    valid_state = valid_contract_states.fetch(method_name)
    result = checker.public_send(method_name, valid_state)

    assert_same valid_state, result, "#{method_name} must return its input unchanged"

    invalid_contract_states.fetch(method_name).each do |invalid_state|
      error = assert_raises(Trustmark::PostconditionError) do
        checker.public_send(method_name, invalid_state)
      end
      assert_match(/postcondition/, error.message, "#{method_name} must reject #{invalid_state.inspect}")
    end
  end

  def deep_dup(value)
    Marshal.load(Marshal.dump(value))
  end

  def assert_bayes_score_contract(classifier, scores, text)
    state = whole_model_state(classifier)
    count_by_name = state[:categories].keys.to_h do |category|
      [category.to_s, state[:category_counts].fetch(category, 0)]
    end

    assert_equal count_by_name.keys.sort, scores.keys.sort
    scores.each do |name, score|
      if count_by_name.fetch(name).zero?
        assert_equal(-Float::INFINITY, score, "zero-document category #{name} must score -Infinity for #{text.inspect}")
      else
        assert score.is_a?(Float) && score.finite?, "score must be finite for #{name}"
        assert_operator score, :<=, 0, "log probability must be nonpositive for #{name}"
      end
    end
    score_state = {
      categories: state[:categories],
      category_counts: state[:category_counts],
      scores: scores
    }

    assert_same score_state, contract_checker.check_bayes_scores(score_state)
  end

  def assert_softmax_contract(log_scores)
    probabilities = stable_softmax(log_scores)

    assert(probabilities.values.all? { |value| value.finite? && value.between?(0.0, 1.0) })
    assert_in_delta 1.0, probabilities.values.sum, 1e-12
  end

  def stable_softmax(log_scores)
    maximum = log_scores.values.max
    weights = log_scores.transform_values { |score| Math.exp(score - maximum) }
    total = weights.values.sum
    weights.transform_values { |weight| weight / total }
  end

  def assert_logistic_probability_contract(model, probabilities, text)
    names = model.categories.map(&:to_s).sort

    assert_equal names, probabilities.keys.sort
    probabilities.each do |name, value|
      assert value.is_a?(Float) && value.finite?, "probability must be finite for #{name} in #{text.inspect}"
      assert value.between?(0.0, 1.0), "probability must be in [0, 1] for #{name}"
    end
    assert_in_delta 1.0, probabilities.values.sum, 1e-9, "probabilities must sum to 1 for #{text.inspect}"
    probability_state = { categories: model.categories, probabilities: probabilities }

    assert_same probability_state, contract_checker.check_logistic_probabilities(probability_state)
  end

  def assert_logistic_logit_contract(model, logits, text)
    names = model.categories.map(&:to_s).sort

    assert_equal names, logits.keys.sort
    logits.each do |name, value|
      assert value.is_a?(Float) && value.finite?, "logit must be finite for #{name} in #{text.inspect}"
    end
    logit_state = { categories: model.categories, logits: logits }

    assert_same logit_state, contract_checker.check_logistic_logits(logit_state)
  end
end
