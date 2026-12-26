# Packed Bayes inference

Packed inference uses [PackedArena](https://github.com/lucash-org/packed-arena),
which is an optional gem. Add it to your application:

```bash
bundle add packed_arena
```

Classifier uses it automatically when a compatible version is installed.
Without it, or with an incompatible version, Bayes uses the Ruby scorer and
gives the same results. `packed_inference` then raises a `LoadError` that names
the compatible versions.

On supported CRuby/macOS and Linux platforms, RubyGems selects a precompiled
gem (glibc on Linux). Alpine/musl, Windows, and other platforms without a
matching binary may require a Rust/C toolchain to build it from source.

```ruby
require 'classifier'

model = Classifier::Bayes.new(:spam, :ham)
model.train(spam: 'buy cheap prizes', ham: 'meeting tomorrow')

model.classify('cheap prizes')   # => "Spam"; first call uses Ruby
model.classify('meeting')        # creates cache, fills queried terms
model.classify('meeting')        # reuses cached weights

model.train(ham: 'cheap prizes') # releases stale weights
model.classify('cheap prizes')   # uses current training counts
model.classify('meeting')        # rebuilds the cache on reuse
```

The standard `classify`, `classifications`, and serial `classify_batch` paths
use the cache when the gem is installed. The first scoring call per model generation
uses the original Ruby scorer, so one-shot CLI calls and the first call after
training do not compile a native table. The second call creates a cache under
the Bayes mutex; only known terms actually queried get a row. Unknown tokens
share one default row and are never retained as vocabulary entries. Training,
untraining, category removal, or loading invalidates the cache. It does not
change tokenizer behavior or the JSON and Marshal formats.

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

The explicit snapshot interns each distinct category-count vector during
compilation; the default cache instead writes each queried known term's
log-likelihood vector on demand, without copying the training hashes.
Inference maps distinct terms to row IDs; a bounded indexed column
sum uses the same compensated summation order as Ruby. For unusually long
documents it reads the individual rows and sums them in Ruby rather than
combining partial sums that could change a tie or score.

## Experimental comparison

Compared native packed scoring and the default cached Bayes API with the
original Ruby scorer on a Mac Studio
with Ruby 4.0.10, using the seven public Bayes models from
[classifier-models](https://github.com/cardmagic/classifier-models/tree/10ee879):
2,002 pretokenized inputs and 606 end-to-end text inputs per model (18,256
total). Every score and label matched exactly. Median results from five
rotating trials using the candidate FloatRows binding and Classifier's
locally compiled native stemmer:

| Model | Snapshot scoring speedup | Warm default speedup | Explicit snapshot table size change |
| --- | ---: | ---: | ---: |
| SMS spam | 2.0× | 1.09× | −14% |
| IMDb sentiment | 1.8× | 1.18× | −48% |
| Toxic comments | 2.1× | 0.99× | +7% |
| AG News | 3.2× | 1.24× | −3% |
| BBC News | 3.6× | 1.18× | −40% |
| Emotion detection | 5.3× | 1.31× | −14% |
| Language detection | 5.5× | 1.82× | +41% |

The table-size column compares retained count/log-likelihood tables and
vocabulary indexes, not total process RSS; the default cache retains the
original model counts plus only queried weights. In this benchmark after 606 text inputs, the automatic cache retained
4,910–8,433 known terms per model and an additional 0.34–2.44 MiB of indexed
row/table storage (not process RSS). These timings measure warmed repeated
inference. The eager approach was up to 1.94× slower for short CLI workloads;
with demand-driven rows, the same one-, 100- and 1,000-line language-detection
runs were within roughly 4% of the original CLI. Small-model process-start
timings were more variable (SMS one-input median 245 ms original, 317 ms
candidate in the final three-run comparison); the native cache was not built
on those one-input calls. Ten post-training calls per model matched original
scores, with medians 0.26–0.42 ms for SMS and 8.56–9.73 ms for IMDb and
language detection in the final comparison. Results depend on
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

To reproduce the cold CLI and post-training comparison, compile both checkouts
with the same Ruby and use:

```sh
ruby -Ilib benchmark/packed_inference_cold.rb /path/to/old/classifier /path/to/classifier-models/models
```

The native regression tests require FloatRows; missing native support is not
a successful test run.
