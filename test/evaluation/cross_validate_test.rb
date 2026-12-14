require_relative '../test_helper'
require_relative '../../benchmarks/lib/g4/metrics'
require_relative '../../benchmarks/lib/g4/split'

class CrossValidateTest < Minitest::Test
  TWENTY_LABELS = %w[
    alt.atheism comp.graphics comp.os.ms-windows.misc comp.sys.ibm.pc.hardware
    comp.sys.mac.hardware comp.windows.x misc.forsale rec.autos rec.motorcycles
    rec.sport.baseball rec.sport.hockey sci.crypt sci.electronics sci.med sci.space
    soc.religion.christian talk.politics.guns talk.politics.mideast talk.politics.misc
    talk.religion.misc
  ].freeze

  WORDS = {
    spam: %w[cheap pills viagra prize lottery winner cash offer discount bonus],
    ham: %w[meeting agenda project report schedule budget review notes deadline lunch],
    sports: %w[football soccer baseball hockey goal referee stadium player coach league]
  }.freeze

  class RecordingModel
    def initialize(seen, &predict)
      @seen = seen
      @predict = predict
    end

    def classify(text)
      @seen << text
      @predict&.call(text)
    end
  end

  class ScriptedModel
    def initialize(script)
      @script = script.transform_values(&:dup)
    end

    def classify(text)
      @script.fetch(text).shift
    end
  end

  # --- Folds ------------------------------------------------------------------

  def test_folds_match_the_harness_on_sms_shaped_rows
    rows = sms_rows

    assert_equal G4::Split.stratified_folds(rows, folds: 5, seed: 42), observed_folds(rows, folds: 5, seed: 42)
  end

  def test_folds_match_the_harness_on_twenty_newsgroups_shaped_rows
    rows = twenty_newsgroups_rows

    assert_equal G4::Split.stratified_folds(rows, folds: 5, seed: 42), observed_folds(rows, folds: 5, seed: 42)
  end

  def test_each_label_count_in_a_fold_is_within_one_of_its_share
    rows = twenty_newsgroups_rows + [['zz.rare', 'rare post 1'], ['zz.rare', 'rare post 2']]
    totals = rows.map(&:first).tally

    observed_folds(rows, folds: 5, seed: 42).map(&:last).each do |validation|
      counts = validation.map(&:first).tally

      totals.each do |label, total|
        assert_operator (counts.fetch(label, 0) - total.fdiv(5)).abs, :<=, 1, "#{label} is not stratified"
      end
    end
  end

  def test_validation_folds_partition_the_examples
    rows = sms_rows
    folds = observed_folds(rows, folds: 5, seed: 42)
    validated = folds.flat_map(&:last)

    assert_equal rows.map(&:object_id).sort, validated.map(&:object_id).sort
    folds.each do |train, validation|
      assert_equal rows.size, train.size + validation.size
      assert_empty train.map(&:object_id) & validation.map(&:object_id)
    end
  end

  def test_same_examples_folds_and_seed_give_the_same_folds
    rows = twenty_newsgroups_rows

    assert_equal observed_folds(rows, folds: 5, seed: 42), observed_folds(rows, folds: 5, seed: 42)
    refute_equal observed_folds(rows, folds: 5, seed: 42), observed_folds(rows, folds: 5, seed: 7)
  end

  def test_the_global_random_generator_is_left_alone
    Kernel.srand(1234)
    expected = rand
    Kernel.srand(1234)

    Classifier::Evaluation.cross_validate(sms_rows, folds: 5, seed: 42) { RecordingModel.new([]) }

    assert_equal 1234, Random.seed
    assert_equal expected, rand
  end

  # --- Scores -----------------------------------------------------------------

  def test_scores_match_the_harness_metrics
    rows = sms_rows
    labels = %w[ham spam]
    predict = method(:parity_prediction)
    result = Classifier::Evaluation.cross_validate(rows, folds: 5, seed: 42) { RecordingModel.new([], &predict) }

    scores = G4::Split.stratified_folds(rows, folds: 5, seed: 42).map do |_train, validation|
      G4::Metrics.score(validation.map(&:first), validation.map { |_, text| predict.call(text) }, labels)
    end
    scores.zip(result.folds).each do |score, fold|
      assert_equal score[:accuracy], fold.accuracy
      assert_equal score[:macro_f1], fold.macro_f1
      assert_equal(score[:per_class].transform_values { |s| s[:f1] }, fold.per_class_f1)
    end
    assert_equal G4::Metrics.mean_sd(scores.map { |s| s[:accuracy] }), result.accuracy
    assert_equal G4::Metrics.mean_sd(scores.map { |s| s[:macro_f1] }), result.macro_f1
    assert_equal G4::Metrics.mean_sd(scores.map { |s| s[:per_class]['spam'][:f1] }), result.per_class_f1['spam']
  end

  def test_hand_computed_three_fold_fixture
    result = hand_fixture_result

    assert_equal [0, 1, 2], result.folds.map(&:index)
    assert_equal [4, 4, 2], result.folds.map(&:validation_size)
    assert_equal [1.0, 0.5, 0.5], result.folds.map(&:accuracy)
    assert_equal [1.0, 0.5, 1.0 / 3], result.folds.map(&:macro_f1)
    assert_equal [{ eggs: 1.0, ham: 1.0, spam: 1.0 },
                  { eggs: 1.0, ham: 0.0, spam: 0.5 },
                  { eggs: 0.0, ham: 1.0, spam: 0.0 }], result.folds.map(&:per_class_f1)
    assert_equal 42, result.seed
    assert_equal 3, result.fold_count
  end

  def test_hand_computed_three_fold_fixture_summary
    result = hand_fixture_result

    assert_equal({ mean: 2.0 / 3, sd: Math.sqrt(1.0 / 12), values: [1.0, 0.5, 0.5] }, result.accuracy)
    assert_equal({ mean: (1.5 + (1.0 / 3)) / 3, sd: Math.sqrt(13.0 / 108), values: [1.0, 0.5, 1.0 / 3] }, result.macro_f1)
    two_thirds = 2.0 / 3
    one_one_zero_sd = Math.sqrt((((1 - two_thirds)**2) + ((1 - two_thirds)**2) + (two_thirds**2)) / 2)

    assert_equal({ eggs: { mean: two_thirds, sd: one_one_zero_sd, values: [1.0, 1.0, 0.0] },
                   ham: { mean: two_thirds, sd: one_one_zero_sd, values: [1.0, 0.0, 1.0] },
                   spam: { mean: 0.5, sd: 0.5, values: [1.0, 0.5, 0.0] } }, result.per_class_f1)
  end

  def test_a_rare_label_stays_in_every_macro_f1_average
    rows = labeled(:ham, 6) + labeled(:spam, 6) + labeled(:eggs, 1)
    trained_without_eggs = 0
    result = Classifier::Evaluation.cross_validate(rows, folds: 3, seed: 42) do |train_rows|
      trained_without_eggs += 1 if train_rows.none? { |label, _| label == :eggs }
      oracle(rows)
    end

    assert_equal 1, trained_without_eggs
    assert_equal [1.0, 1.0, 1.0], result.accuracy[:values]
    assert_equal [1.0, 2.0 / 3, 2.0 / 3], result.macro_f1[:values]
    assert_equal [1.0, 0.0, 0.0], result.per_class_f1[:eggs][:values]
  end

  # --- Classifiers ------------------------------------------------------------

  def test_bayes_on_three_classes
    result = cross_validate_words do |train_rows|
      model = Classifier::Bayes.new(*WORDS.keys)
      train_rows.each { |label, text| model.train(label, text) }
      model
    end

    assert_perfect result
  end

  def test_logistic_regression_on_three_classes
    result = cross_validate_words do |train_rows|
      model = Classifier::LogisticRegression.new(*WORDS.keys)
      train_rows.each { |label, text| model.train(label, text) }
      Kernel.srand(42)
      model.fit
      model
    end

    assert_perfect result
  end

  def test_lsi_on_three_classes
    result = cross_validate_words(per_label: 3, folds: 3) do |train_rows|
      model = Classifier::LSI.new(auto_rebuild: false)
      train_rows.each { |label, text| model.add_item(text, label) }
      model.build_index
      model
    end

    assert_perfect result
  end

  def test_knn_on_three_classes
    result = cross_validate_words(per_label: 3, folds: 3) do |train_rows|
      model = Classifier::KNN.new(k: 3)
      train_rows.each { |label, text| model.add(label => text) }
      model
    end

    assert_perfect result
  end

  def test_twenty_classes_with_newsgroup_labels
    rows = twenty_newsgroups_rows
    gold = rows.to_h { |label, text| [text, label] }
    result = Classifier::Evaluation.cross_validate(rows, folds: 5, seed: 42) do
      RecordingModel.new([]) { |text| gold.fetch(text).prepare_category_name.to_s }
    end

    assert_equal TWENTY_LABELS, result.per_class_f1.keys
    assert_equal [1.0] * 5, result.macro_f1[:values]
    assert_equal 'Rec.autos', 'rec.autos'.prepare_category_name.to_s
  end

  # --- Labels -----------------------------------------------------------------

  def test_a_prediction_matches_its_label_as_a_string_or_as_a_category_name
    assert_in_delta(1.0, mapped_accuracy(%i[ham spam]) { |label| label.prepare_category_name.to_s })
    assert_in_delta(1.0, mapped_accuracy(%i[ham spam], &:prepare_category_name))
    assert_in_delta(1.0, mapped_accuracy(%i[ham spam], &:to_s))
    assert_in_delta(1.0, mapped_accuracy(%w[ham spam], &:to_sym))
    assert_in_delta(1.0, mapped_accuracy(%w[rec.autos sci.space]) { |label| label.prepare_category_name.to_s })
    assert_in_delta(1.0, mapped_accuracy(%i[ham_radio spam]) { |label| label.prepare_category_name.to_s })
  end

  def test_other_predictions_are_wrong
    assert_in_delta(0.0, mapped_accuracy(%i[ham spam]) { |label| label.to_s.upcase })
    assert_in_delta(0.0, mapped_accuracy(%i[ham spam]) { |_label| nil })
    assert_in_delta(0.0, mapped_accuracy(%i[ham spam]) { |label| label == :ham ? :spam : :ham })
    assert_in_delta(0.0, mapped_accuracy(['', 'spam']) { |_label| nil })
  end

  def test_labels_of_different_types_sort_by_their_string_form
    rows = labeled(:spam, 4) + labeled('ham', 4) + labeled(:eggs, 4)
    by_text = rows.to_h { |row| [row.last, row] }
    harness = G4::Split.stratified_folds(rows.map { |label, text| [label.to_s, text] }, folds: 2, seed: 42)
    expected = harness.map { |parts| parts.map { |part| part.map { |_, text| by_text.fetch(text) } } }
    result = Classifier::Evaluation.cross_validate(rows, folds: 2, seed: 42) { oracle(rows) }

    assert_equal expected, observed_folds(rows, folds: 2, seed: 42)
    assert_equal [:eggs, 'ham', :spam], result.per_class_f1.keys
    assert_equal [1.0, 1.0], result.macro_f1[:values]
  end

  def test_labels_that_ruby_can_sort_keep_their_natural_order
    rows = labeled(10, 3) + labeled(2, 3)
    result = Classifier::Evaluation.cross_validate(rows, folds: 3, seed: 42) { oracle(rows) }

    assert_equal G4::Split.stratified_folds(rows, folds: 3, seed: 42), observed_folds(rows, folds: 3, seed: 42)
    assert_equal [2, 10], result.per_class_f1.keys
  end

  def test_bayes_with_labels_of_different_types
    rows = word_rows(per_label: 10).map { |label, text| [label == :ham ? 'ham' : label, text] }
    result = Classifier::Evaluation.cross_validate(rows, folds: 5, seed: 42) do |train_rows|
      model = Classifier::Bayes.new(:spam, 'ham', :sports)
      train_rows.each { |label, text| model.train(label, text) }
      model
    end

    assert_equal ['ham', :spam, :sports], result.per_class_f1.keys
    assert_equal [1.0] * 5, result.macro_f1[:values]
  end

  def test_labels_with_the_same_category_name_raise_before_training
    [%w[spam Spam], [:spam, 'spam'], [:foo_bar, 'Foo bar']].each do |first, second|
      rows = labeled(first, 3) + labeled(second, 3)

      error = assert_raises(ArgumentError) do
        Classifier::Evaluation.cross_validate(rows, folds: 3, seed: 42) { flunk 'the block must not run' }
      end
      assert_match(/same category name/, error.message)
    end
  end

  # --- Arguments --------------------------------------------------------------

  def test_invalid_arguments_raise_before_training
    rows = labeled(:ham, 3) + labeled(:spam, 3)
    {
      'empty' => [[], 2],
      'at least 2' => [rows, 1],
      'Integer' => [rows, 2.0],
      'exceeds' => [rows, 7],
      'largest label' => [rows, 4]
    }.each do |message, (examples, folds)|
      error = assert_raises(ArgumentError) do
        Classifier::Evaluation.cross_validate(examples, folds: folds, seed: 42) { flunk 'the block must not run' }
      end
      assert_includes error.message, message
    end
  end

  def test_nil_gold_labels_raise_before_training
    rows = labeled(:spam, 3) + labeled(:ham, 3) + labeled(nil, 3)

    error = assert_raises(ArgumentError) do
      Classifier::Evaluation.cross_validate(rows, folds: 3, seed: 42) { flunk 'the block must not run' }
    end
    assert_match(/nil gold label/, error.message)
  end

  def test_folds_equal_to_the_largest_label_count_is_accepted
    rows = labeled(:ham, 3) + labeled(:spam, 1)
    result = Classifier::Evaluation.cross_validate(rows, folds: 3, seed: 42) { oracle(rows) }

    assert_equal [2, 1, 1], result.folds.map(&:validation_size)
  end

  # --- Result -----------------------------------------------------------------

  def test_the_result_is_read_only
    result = hand_fixture_result

    [result, result.folds, result.folds.first, result.folds.first.per_class_f1, result.accuracy,
     result.accuracy[:values], result.per_class_f1, result.per_class_f1[:ham]].each do |part|
      assert_predicate part, :frozen?
    end
    refute_respond_to result, :accuracy=
    refute_respond_to result.folds.first, :accuracy=
  end

  private

  def observed_folds(rows, folds:, seed:)
    observed = []
    Classifier::Evaluation.cross_validate(rows, folds: folds, seed: seed) do |train_rows|
      seen = []
      observed << [train_rows, seen]
      RecordingModel.new(seen)
    end
    by_text = rows.to_h { |row| [row.last, row] }
    observed.map { |train, seen| [train, seen.map { |text| by_text.fetch(text) }] }
  end

  def parity_prediction(text)
    return nil if text.end_with?('5')

    text.end_with?('3', '7') ? 'spam' : 'ham'
  end

  def sms_rows
    rows = (1..87).map { |i| ['ham', "ham message #{i}"] } + (1..13).map { |i| ['spam', "spam message #{i}"] }
    rows.shuffle(random: Random.new(7))
  end

  def twenty_newsgroups_rows
    rows = TWENTY_LABELS.each_with_index.flat_map do |label, j|
      (1..(8 + (j % 7))).map { |i| [label, "#{label} post #{i}"] }
    end
    rows.shuffle(random: Random.new(11))
  end

  def labeled(label, count)
    (1..count).map { |i| [label, "#{label} example #{i}"] }
  end

  def oracle(rows)
    gold = rows.to_h { |label, text| [text, label] }
    RecordingModel.new([]) { |text| gold.fetch(text) }
  end

  def hand_fixture_result
    rows = ([[:eggs, 'eggs']] * 2) + ([[:ham, 'ham']] * 3) + ([[:spam, 'spam']] * 5)
    scripts = [
      { 'eggs' => ['Eggs'], 'ham' => ['Ham'], 'spam' => %w[Spam spam] },
      { 'eggs' => [:eggs], 'ham' => [:spam], 'spam' => [:spam, nil] },
      { 'ham' => ['ham'], 'spam' => ['Unknown'] }
    ]
    Classifier::Evaluation.cross_validate(rows, folds: 3, seed: 42) { ScriptedModel.new(scripts.shift) }
  end

  def cross_validate_words(per_label: 10, folds: 5, &)
    Classifier::Evaluation.cross_validate(word_rows(per_label: per_label), folds: folds, seed: 42, &)
  end

  def word_rows(per_label:)
    WORDS.flat_map do |label, words|
      (0...per_label).map { |i| [label, words.rotate(i).first(4).join(' ')] }
    end
  end

  def assert_perfect(result)
    assert_equal %i[ham spam sports], result.per_class_f1.keys
    assert_equal [1.0] * result.fold_count, result.accuracy[:values]
    assert_equal [1.0] * result.fold_count, result.macro_f1[:values]
  end

  def mapped_accuracy(labels, &)
    rows = labels.flat_map { |label| labeled(label, 4) }
    form = rows.to_h { |label, text| [text, yield(label)] }
    result = Classifier::Evaluation.cross_validate(rows, folds: 2, seed: 42) do
      RecordingModel.new([]) { |text| form.fetch(text) }
    end
    result.accuracy[:mean]
  end
end
