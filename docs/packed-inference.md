# Automatic packed Bayes inference

Classifier installs [PackedArena](https://github.com/lucash-org/packed-arena)
as a runtime dependency. On supported CRuby/macOS and Linux platforms, RubyGems
selects a precompiled gem. Other platforms may require Rust and native build
tools.

```ruby
require 'classifier'

model = Classifier::Bayes.new(:spam, :ham)
model.train(spam: 'buy cheap prizes', ham: 'meeting tomorrow')

model.classify('cheap prizes')   # => "Spam"; lazily builds native scoring cache
model.classify('meeting')        # reuses the same cache

model.train(ham: 'cheap prizes') # releases stale weights
model.classify('cheap prizes')   # builds from current training counts
```

The standard `classify`, `classifications`, and serial `classify_batch` paths
use the cache without any opt-in. The scoring cache is built under the Bayes
mutex and reused until training, untraining, category removal, or loading
replaces the scoring state. It does not change tokenizer behavior or the JSON
and Marshal formats.

Parallel Ractor batches still use their existing Ruby scoring path. The Ruby
scorer also handles models beyond native limits (including over 256 categories),
models with overridden scoring methods, unavailable native support, and shallow
copies or models whose mutable category count hashes have been exposed by
`add_category`. The latter two can share or mutate model data outside the
normal training methods, so caching their weights would risk stale scores.
A restored model can use native scoring again.

For an independent read-only snapshot instead, use:

```ruby
snapshot = model.packed_inference
begin
  snapshot.classify('cheap prizes')
  snapshot.classify_batch(['cheap prizes', 'meeting'])
ensure
  snapshot.close
end
```

An explicitly created snapshot does not change when the original model is
retrained. Its custom tokenizer must support configuration serialization;
ordinary automatic scoring uses the live tokenizer and has no such requirement.

Each distinct word's category-count vector is interned during compilation,
then discarded after its log-likelihood vector is written to immutable numeric
rows. Inference maps distinct terms to row IDs; a bounded indexed column
sum uses the same compensated summation order as Ruby. For unusually long
documents it reads the individual rows and sums them in Ruby rather than
combining partial sums that could change a tie or score.

## Experimental comparison

Compared native packed scoring and the default cached Bayes API with the original Ruby scorer on a Mac Studio
with Ruby 4.0.10, using the seven public Bayes models from
[classifier-models](https://github.com/cardmagic/classifier-models/tree/10ee879):
2,002 pretokenized inputs and 606 end-to-end text inputs per model (18,256
total). Every score and label matched exactly. Median results from five
rotating trials using the candidate FloatRows binding and Classifier's
locally compiled native stemmer:

| Model | Scoring speedup | End-to-end speedup | Retained table size change |
| --- | ---: | ---: | ---: |
| SMS spam | 2.0× | 1.08× | −14% |
| IMDb sentiment | 1.9× | 1.12× | −48% |
| Toxic comments | 1.8× | 1.04× | +7% |
| AG News | 3.1× | 1.20× | −3% |
| BBC News | 4.2× | 1.17× | −40% |
| Emotion detection | 4.7× | 1.31× | −14% |
| Language detection | 5.2× | 1.66× | +41% |

The table-size column compares retained count/log-likelihood tables and
vocabulary indexes, not total process RSS; the default cache retains the original model
counts as well as the packed weights. This increases retained memory compared
with the uncached model. Building the cache takes time and temporary storage;
these timings measure warmed repeated inference, not the first call after
training. Results depend on
Ruby, hardware, vocabulary and tokenization.

To check actual parity and invalidation:

```sh
bundle exec ruby -Ilib test/bayes/packed_inference_test.rb
```

To repeat the seven-model comparison with your own machine and a local
checkout of the public classifier-models repository:

```sh
ruby -Ilib benchmark/packed_inference.rb /path/to/classifier-models/models
```

The native regression tests require FloatRows; missing native support is not a successful test run.
