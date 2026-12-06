# Logistic Regression

`Classifier::LogisticRegression` is a linear classifier. It gives calibrated
probabilities that sum to 1.0, which Bayes does not.

## Train, fit, then classify

Unlike Bayes, this classifier needs a `fit` call after training. `classify`
raises `Classifier::NotFittedError` before that call.

```ruby
require "classifier"

classifier = Classifier::LogisticRegression.new(:positive, :negative)
classifier.train(positive: "love amazing great wonderful")
classifier.train(negative: "hate terrible awful bad")
classifier.fit

classifier.classify("I love it!")
# => "Positive"
```

Train more documents at any time. Call `fit` again before the next classify.

```ruby
classifier.fitted?
# => true
```

## Probabilities

```ruby
classifier.probabilities("I love it!")
# => {"Positive" => 0.8022701467464625, "Negative" => 0.1977298532535375}
```

The values sum to 1.0. `fit` shuffles the training documents, so the last
digits can differ from run to run. Use `classifications` for the raw scores
before the softmax:

```ruby
classifier.classifications("I love it!")
# => {"Positive" => 0.7002718354506408, "Negative" => -0.7002718354506409}
```

## Inspect the weights

`weights` shows which terms drive a category:

```ruby
classifier.weights("positive")
# => {love: 0.7002, amaz: 0.7002, great: 0.7002, wonder: 0.7002,
#     hate: -0.7002, terribl: -0.7002, aw: -0.7002, bad: -0.7002}
```

The keys are Porter stems. The order runs by **absolute** value, so the terms
that matter most come first whichever way they point. A positive weight argues
for the category and a negative weight argues against it.

`limit` caps the count:

```ruby
classifier.weights("positive", limit: 3)
```

Terms of equal absolute weight tie, and a tie has no defined order. A toy
corpus like the one above gives every term the same magnitude, so `limit` there
returns an arbitrary three. Real training data separates the weights.

## Tuning

```ruby
Classifier::LogisticRegression.new(
  :positive, :negative,
  learning_rate: 0.1,
  regularization: 0.01,
  max_iterations: 100,
  tolerance: 1e-4,
  feature_scaling: :log_normalized,
  min_word_length: 3,
  tokenizer: nil
)
```

| Parameter | Default | Effect |
|:--|:--|:--|
| `learning_rate` | 0.1 | Step size per iteration. Raise it to train faster, lower it for stability |
| `regularization` | 0.01 | L2 penalty. Raise it to reduce overfit |
| `max_iterations` | 100 | Passes over the training data during `fit` |
| `tolerance` | 1e-4 | `fit` stops early when the training loss changes by less than this between passes |
| `feature_scaling` | `:log_normalized` | How word counts become features. See below |
| `min_word_length` | 3 | Drop words shorter than this |
| `tokenizer` | `nil` | Your own tokenizer, such as `Classifier::Tokenizer::NGram`; it ignores `min_word_length`. See [Tokenizers](tokenizers.md) |

## Feature scaling

With the default `:log_normalized`, each document becomes a vector of
`log(1 + count)` values scaled to length 1. A long document then counts no
more than a short one, and a word repeated many times does not swamp the
others. Words the model never saw in training are left out before scaling.

`feature_scaling: :counts` uses raw word counts, as classifier 2.7.2 did.
Given the same options, training data, and random seed, it trains the same
weights as 2.7.2.

```ruby
Classifier::LogisticRegression.new(:positive, :negative, feature_scaling: :counts)
```

A saved model keeps its `feature_scaling`. Models saved by 2.7.2 have none
and load as `:counts`, so they score exactly as before, also after you train
and `fit` them again.

## Categories

```ruby
classifier.categories
# => ["Positive", "Negative"]

classifier.add_category(:neutral)
```

Call `fit` again after you add a category and train it.

## Save and load

```ruby
classifier.save_to_file("model.json")
loaded = Classifier::LogisticRegression.load_from_file("model.json")
```

A saved model keeps its fitted weights, so a loaded model classifies with no
further `fit`.

See [Persistence](persistence.md) and [Streaming](streaming.md).
