# k-Nearest Neighbors

`Classifier::KNN` classifies text by the categories of its nearest examples. It
shows which examples drove the answer, which makes it useful when you must
explain a result.

It builds on [LSI](lsi.md) for the similarity measure.

## Add examples and classify

```ruby
require "classifier"

knn = Classifier::KNN.new(k: 3)
%w[laptop coding software developer programming].each { |w| knn.add(tech: w) }
%w[football basketball soccer goal team].each { |w| knn.add(sports: w) }

knn.classify("programming code")
# => "tech"
```

`train` is an alias of `add`, so the call reads the same as Bayes:

```ruby
knn.train(tech: "compiler", sports: "referee")
```

## See the neighbors

```ruby
knn.classify_with_neighbors("programming code")
```

The result holds the winning category, the `k` nearest neighbors, the vote
tally, and a confidence value:

```ruby
{
  category: "tech",
  neighbors: [
    { item: "programming", category: "tech", similarity: 0.9999999999999993 },
    { item: "coding",      category: "tech", similarity: 0.9999999999999992 },
    { item: "team",        category: "sports", similarity: 2.6e-16 }
  ],
  votes: { "tech" => 2.0 },
  confidence: 1.0
}
```

`confidence` is the winning share of the votes. A neighbor with a similarity of
`Classifier::KNN::NOISE_SIMILARITY` (1e-9) or less, such as `team` here, stays in
the list but does not vote. When no neighbor is similar, for example for a text
without known words, all of them vote.

## Choose k

`k` sets how many of the nearest neighbors can vote. It defaults to 5.

```ruby
knn = Classifier::KNN.new(k: 3)
knn.k          # => 3
knn.k = 5
```

A small `k` follows the data closely and reacts to noise. A large `k` smooths
the boundary. Keep `k` at or below the number of examples you added.

## Weighted voting

By default every similar neighbor casts an equal vote. Weighted voting scales
each vote by similarity, so a close neighbor counts for more:

```ruby
knn = Classifier::KNN.new(k: 5, weighted: true)
```

Set it later with `knn.weighted = true`.

## Tokenizer

`tokenizer:` is passed to the LSI index that KNN builds on, so examples and
queries use it. See [Tokenizers](tokenizers.md).

```ruby
knn = Classifier::KNN.new(k: 3, tokenizer: Classifier::Tokenizer::NGram.new(range: [1, 2]))
```

## Inspect the model

```ruby
knn.categories                   # => ["tech", "sports"]
knn.items                        # every added example
knn.categories_for("programming")
knn.remove_item("programming")
```

## Save and load

```ruby
knn.save_to_file("model.json")
loaded = Classifier::KNN.load_from_file("model.json")
```

See [Persistence](persistence.md).
