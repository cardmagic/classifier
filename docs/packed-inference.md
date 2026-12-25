# Packed Bayes inference (optional)

For a trained `Classifier::Bayes` model, `packed_inference` creates a
read-only version of its scoring state. It requires a version of the optional
[`packed_arena` gem](https://github.com/lucash-org/packed-arena) that exposes
`PackedArena::FloatRows`. If using Bundler, add the gem to your application's
Gemfile. Classifier does not install it or require it for ordinary use.

```ruby
require 'classifier'

model = Classifier::Bayes.new(:spam, :ham)
model.train(spam: 'buy cheap prizes', ham: 'meeting tomorrow')

snapshot = model.packed_inference
begin
  snapshot.classify('cheap prizes')                    # => "Spam"
  snapshot.classifications('cheap prizes')             # same scores as model
  snapshot.classify_batch(['cheap prizes', 'meeting']) # in input order
ensure
  snapshot.close
end
```

This is an explicit inference snapshot, not a replacement model. Keep the
original model to train, untrain, save or reload. A snapshot keeps its weights
from creation time; retraining the model does not update it. Recreate the
snapshot after loading or retraining. Saved model JSON is unchanged and
snapshots are not serialized. If using a custom tokenizer, it must support
the existing JSON configuration round-trip; the snapshot uses the
reconstructed tokenizer. Stateful tokenizers should encode all scoring
configuration in their saved configuration. Overridden Bayes scoring
methods are not silently bypassed. The snapshot supports up to 256 categories
and does not use Ractors. Close it to release native row storage when finished
(or allow Ruby's GC to reclaim it).

Each distinct word's category-count vector is interned during compilation,
then discarded after its log-likelihood vector is written to immutable numeric
rows. Inference maps the distinct terms to row IDs; one bounded indexed column
sum in the native arena uses the same compensated summation order as Ruby.
For unusually long documents it reads the individual rows and sums them in
Ruby, rather than combining partial sums that could change a tie or score.
Unknown terms, zero priors, and category ordering have the same semantics
as normal Bayes classification.

## Experimental comparison

Compared this snapshot implementation with ordinary Bayes on a Mac Studio
with Ruby 4.0.10, using the seven public Bayes models from
[classifier-models](https://github.com/cardmagic/classifier-models/tree/10ee879):
2,002 pretokenized inputs and 606 end-to-end text inputs per model (18,256
total). Every score and label matched exactly. Median results from five
rotating trials using the candidate FloatRows binding and Classifier's
locally compiled native stemmer:

| Model | Scoring speedup | End-to-end speedup | Retained table size change |
| --- | ---: | ---: | ---: |
| SMS spam | 2.0× | 1.05× | −14% |
| IMDb sentiment | 2.3× | 1.17× | −48% |
| Toxic comments | 2.2× | 1.06× | +7% |
| AG News | 3.2× | 1.26× | −3% |
| BBC News | 4.0× | 1.23× | −40% |
| Emotion detection | 4.6× | 1.36× | −14% |
| Language detection | 5.4× | 1.72× | +41% |

The table-size column compares retained count/log-likelihood tables and
vocabulary indexes, not total process RSS; retaining the original model
retains its own memory. Building the snapshot also takes time and temporary
storage, so this is best suited to repeated inference. Results depend on
Ruby, hardware, vocabulary and tokenization.

To check actual parity with the optional dependency installed:

```sh
REQUIRE_PACKED_ARENA=1 ruby -Ilib test/bayes/packed_inference_test.rb
```

To repeat the seven-model comparison with your own machine and a local
checkout of the public classifier-models repository:

```sh
ruby -Ilib benchmark/packed_inference.rb /path/to/classifier-models/models
```

The ordinary test suite still works without the optional dependency.
