# Cross-validation

`Classifier::Evaluation.cross_validate` tells you how much a score changes
from one part of your data to the next. It splits labeled examples into
stratified folds. It trains a new model for each fold and tests that model on
the examples that the model did not see. It reports accuracy, macro-F1, and
F1 for each label, per fold and as a mean with a sample standard deviation.

## Run cross-validation

```ruby
require "classifier"

examples = [
  [:spam, "cheap pills for sale"], [:spam, "win a cash prize now"],
  [:spam, "cheap watches and pills"], [:spam, "claim your free prize"],
  [:spam, "free cash offer today"], [:spam, "meeting about cheap pills"],
  [:ham, "meeting notes from monday"], [:ham, "project review at noon"],
  [:ham, "lunch with the team today"], [:ham, "budget report attached"],
  [:ham, "notes from the project review"], [:ham, "free for lunch on friday"]
]

result = Classifier::Evaluation.cross_validate(examples, folds: 3, seed: 42) do |train_rows|
  bayes = Classifier::Bayes.new(:spam, :ham)
  train_rows.each { |label, text| bayes.train(label, text) }
  bayes
end

result.accuracy
# => { mean: 0.8333333333333334, sd: 0.28867513459481287, values: [1.0, 1.0, 0.5] }
result.macro_f1
# => { mean: 0.8333333333333334, sd: 0.28867513459481287, values: [1.0, 1.0, 0.5] }
result.per_class_f1[:spam]
# => { mean: 0.8333333333333334, sd: 0.28867513459481287, values: [1.0, 1.0, 0.5] }
result.seed        # => 42
result.fold_count  # => 3
```

`examples` is an Array of `[label, text]` pairs. `folds:` and `seed:` are
required.

## The block

The block runs one time for each fold. It gets the training rows of that fold,
as `[label, text]` pairs. It must return a new, trained object that responds
to `classify(text)`. Do not use one model for two folds. If you do, a fold
tests the model on rows that it saw during training.

The same block shape works for all classifiers:

```ruby
# Logistic Regression
lr = Classifier::LogisticRegression.new(:spam, :ham)
train_rows.each { |label, text| lr.train(label, text) }
Kernel.srand(42)
lr.fit
lr

# LSI: add every row, then build the index one time
lsi = Classifier::LSI.new(auto_rebuild: false)
train_rows.each { |label, text| lsi.add_item(text, label) }
lsi.build_index
lsi

# k-Nearest Neighbors
knn = Classifier::KNN.new(k: 3)
train_rows.each { |label, text| knn.add(label => text) }
knn
```

`LogisticRegression#fit` shuffles the rows with Ruby's global random number
generator. To get the same scores on each run, call `Kernel.srand` before
`fit`, as the example shows. `cross_validate` never calls `Kernel.srand` and
never changes the global random number generator.

## Folds

The folds are always stratified. For each label, in sorted label order,
`cross_validate` shuffles the rows of that label with `Random.new(seed)`. It
then deals the rows to the folds in turn, starting at fold 0. If Ruby cannot
compare the labels, for example `:spam` and `"ham"`, `cross_validate` sorts
the labels by their string form. Thus:

- Each example is in exactly one validation fold.
- In each validation fold, the count of each label is within 1 of the label
  total divided by `folds`.
- The same `examples`, in the same order, with the same `folds` and `seed`,
  give the same folds.

`result.folds` holds one entry for each fold, in fold order. Each entry has
`index` (starts at 0), `validation_size`, `accuracy`, `macro_f1`, and
`per_class_f1`:

```ruby
fold = result.folds.last
fold.index            # => 2
fold.validation_size  # => 4
fold.accuracy         # => 0.5
fold.per_class_f1     # => { ham: 0.5, spam: 0.5 }
```

`result.accuracy`, `result.macro_f1`, and each value of `result.per_class_f1`
hold `mean`, `sd`, and `values`. `sd` is the sample standard deviation: it
divides by the fold count minus 1. The result and all of its parts are frozen.

## Scores

- A `nil` prediction is wrong.
- A label with no predictions, or with no examples in a fold, has an F1 of 0
  in that fold.
- Macro-F1 is the mean F1 over all labels in `examples`, not only the labels
  in the fold.

## Rare labels

A label can have fewer examples than `folds`. This does not cause an error.
That label is not in some validation folds. In those folds, its F1 is 0, and
that 0 stays in the macro-F1 mean of the fold. Thus a rare label decreases
macro-F1 in every fold that does not contain it.

A label can also be absent from the training rows of a fold. `cross_validate`
does not do a special operation for this. The block gets the training rows
without that label, and the model only knows the labels that you give it.

## Label names

`Classifier::Bayes` and `Classifier::LogisticRegression` return a category
name, not the label that you trained. For example, `:spam` becomes `"Spam"`.
`Classifier::LSI` and `Classifier::KNN` return the label as you gave it.

A prediction is correct when one of these conditions is true:

- The prediction and the label are equal as strings.
- The prediction is equal to the category name of the label.

All other predictions are wrong. Two labels with the same category name, for
example `"spam"` and `"Spam"`, cause an `ArgumentError` before any training.

## Errors

`cross_validate` raises `ArgumentError` before it calls the block when:

- `examples` is empty.
- An example has a `nil` gold label.
- `folds` is not an Integer, or is less than 2.
- `folds` is more than the count of examples.
- `folds` is more than the count of the largest label. A validation fold
  would then be empty.
- Two labels have the same category name.
