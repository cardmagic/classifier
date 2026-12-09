# Batch classification

`classify_batch` classifies many texts with `Classifier::Bayes` or
`Classifier::LogisticRegression` and returns the labels `classify` returns,
one per text, in input order.

```ruby
classifier = Classifier::Bayes.new(:spam, :ham)
classifier.train(spam: 'Buy cheap pills now', ham: 'Meeting tomorrow at noon')

classifier.classify_batch(['Cheap pills', 'Lunch meeting'])
# => ["Spam", "Ham"]
```

## Ractors (opt-in)

Pass `parallel: true` to spread a batch across Ractors. `workers:` caps their
number; the default is the processor count, at most 8.

```ruby
classifier.classify_batch(texts, parallel: true, workers: 4)
```

Every path returns exactly the labels of `texts.map { |t| classifier.classify(t) }`,
and raises the errors `classify` raises, in the caller. Without
`parallel: true`, no Ractor is created.

With `parallel: true`, the batch runs in one of three modes:

- **Full parallel** (Ruby 4.0 and newer only): the model's tokenizer is
  Ractor-shareable (for example, a frozen object whose `tokenize` uses only
  shareable state) and works in a Ractor. Workers tokenize and score.
- **Hybrid**: the built-in pipeline (no `tokenizer:`), `Tokenizer::Default`,
  `Tokenizer::NGram`, any tokenizer that is not shareable, and, on Ruby 3.3
  and 3.4, every tokenizer. The calling Ractor tokenizes every text and the
  workers score the terms. The built-in stemmers use the fast-stemmer C
  extension, which cannot run outside the main Ractor.
- **Serial**: Ruby older than 3.3 or without a usable `Ractor`, a batch of
  fewer than 256 texts, a batch with a non-String element, an unfitted
  logistic regression, a subclass that overrides `classify`, or a model or
  tokenizer holding a native `Classifier::Linalg` object.

### Why full parallel needs Ruby 4.0

This is a deliberate deviation from issue #237, which allowed full parallel on
Ruby 3.3 and newer. In this project's tests, running Regexp matching
(`String#scan`, `String#sub!`) inside a non-main Ractor crashed Ruby 3.3.14,
3.4.7, and 3.4.13 with a segmentation fault in about a third of the test
processes, and never crashed Ruby 4.0.10. So on Ruby 3.3 and 3.4 the gem never
runs a tokenizer, a probe, or any Regexp in a worker: `parallel: true` is hybrid,
even with a shareable tokenizer. Hybrid workers only do arithmetic on term
counts. Ruby 4.0 and newer run the full-parallel mode.

Workers score a frozen copy of the model taken when the call starts. They never
build, load, or restore a model or tokenizer, and never read
`Classifier.config`, which is not Ractor-safe. Ruby prints a one-time
"Ractor is experimental" warning the first time a Ractor starts in a process.

Whether a mode is faster than serial depends on the Ruby version, the
tokenizer, and the batch size. Measure on your data with
`benchmarks/classify_batch.rb`.
