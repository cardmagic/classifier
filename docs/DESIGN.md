# Design

This page gives an architecture overview of the library in `lib/classifier/`,
the native extensions in `ext/`, and the commands in `exe/`. For what the gem
does, see [Product](PRODUCT.md); for usage, see the [reference](README.md).

## Layout

`require "classifier"` loads `lib/classifier.rb`, which loads the shared
infrastructure first and then each classifier.

| Area | Files | Role |
|:--|:--|:--|
| Entry point | `lib/classifier.rb` | Loads shared modules and all classifiers |
| Classifiers | `lib/classifier/bayes.rb`, `lib/classifier/logistic_regression.rb`, `lib/classifier/lsi.rb`, `lib/classifier/knn.rb`, `lib/classifier/tfidf.rb` | Naive Bayes, logistic regression, LSI, k-nearest neighbors, TF-IDF |
| Tokenization | `lib/classifier/tokenizer.rb`, `lib/classifier/extensions/word_hash.rb` | Tokenizer interface, default pipeline, n-grams |
| Stemmers | `lib/classifier/stemmer.rb`, `lib/classifier/stemmer/porter.rb`, `lib/classifier/stemmer/porter2.rb`, `lib/classifier/extensions/stem_word.rb`, `ext/classifier_stemmer/` | Porter and Porter2, in C with a plain Ruby copy |
| Linear algebra | `lib/classifier/extensions/vector.rb`, `ext/classifier/` | Matrix and vector operations for LSI, in C with a pure Ruby path |
| Persistence | `lib/classifier/storage.rb`, `lib/classifier/storage/`, `lib/classifier/locked_save.rb` | Storage backends and save coordination |
| Streaming | `lib/classifier/streaming.rb`, `lib/classifier/streaming/` | Stream readers, multiple inputs, and progress |
| Batch | `lib/classifier/parallel_batch.rb` | `classify_batch` and optional Ractor parallelism |
| Contracts | `lib/classifier/contracts.rb`, `lib/classifier/contracts/` | Executable contracts and runtime checkers |
| Evaluation | `lib/classifier/evaluation.rb` | Stratified k-fold cross-validation |
| Configuration | `lib/classifier/config.rb` | Global settings |
| Errors | `lib/classifier/errors.rb` | `Classifier::Error` and its subclasses |
| Commands | `lib/classifier/cli.rb`, `lib/classifier/keywords/cli.rb`, `exe/classifier`, `exe/keywords` | The `classifier` and `keywords` commands |
| Rails | `lib/generators/classifier/install/` | `rails generate classifier:install` |

## Classifiers

All classifiers share persistence, tokenizers, and the error hierarchy in
`lib/classifier/errors.rb`. Each model owns its scoring data and keeps its
internal math beside it.

- **Bayes** (`bayes.rb`) trains per-category word counts in one pass.
  `classify` scores with log probabilities for numerical stability and
  `untrain` reverses training. When the optional `packed_arena` gem is
  installed at a compatible version, `bayes/packed_inference.rb` keeps a cache
  of the known terms that have been scored; the first scoring call for each
  model generation uses the Ruby scorer, and training, untraining, category
  removal, or loading releases stale weights. Without `packed_arena`, Bayes
  uses the Ruby scorer and gives the same results. See [Bayes](bayes.md) and
  [Packed inference](packed-inference.md).
- **Logistic Regression** (`logistic_regression.rb`,
  `logistic_regression/training.rb`) trains on counts, then `fit` learns the
  weights. `classify` returns the label, and `probabilities` returns calibrated
  probabilities that sum to 1.0. See
  [Logistic Regression](logistic-regression.md).
- **LSI** (`lsi.rb`) turns documents into term vectors, reduces them with SVD,
  and compares them in the reduced space. `lsi/incremental_svd.rb` updates the
  decomposition with Brand's algorithm in incremental mode, falling back to a
  full rebuild when the vocabulary grows too far. `lsi/content_node.rb` stores
  one document's vectors, `lsi/index_math.rb` holds the shared index math,
  `lsi/summary.rb` builds document summaries, and `lsi/word_list.rb` holds the
  word-list helpers. See [LSI](lsi.md).
- **k-Nearest Neighbors** (`knn.rb`) builds on LSI for its similarity measure
  and votes among the nearest examples; `knn/neighbor_math.rb` holds the
  Z3-verified scalar helpers for neighbor limits and in-flight change tracking.
  See [k-Nearest Neighbors](knn.md).
- **TF-IDF** (`tfidf.rb`) fits a vocabulary and document frequencies, then
  `transform` returns term weights; `tfidf/term_math.rb` holds the Z3-verified
  n-gram windowing helper. See [TF-IDF](tfidf.md).

## Tokenizers and stemmers

A tokenizer is any object that includes `Classifier::Tokenizer` and defines
`tokenize(text)`, which returns the terms in order, repeats included, as
strings. `Tokenizer::Default` is the built-in pipeline as an object and
`Tokenizer::NGram` joins adjacent terms with `_`. A lambda is not accepted
because a model saves its tokenizer's class name and `config`, not the object.

`Classifier::Stemmer` is a separate component from the tokenizer interface. The
built-in `Tokenizer::Default` pipeline calls it for each term after lowercasing,
stop-word removal, and the short-word check, and a custom tokenizer owns
stemming along with the rest of the pipeline. `Classifier::Stemmer` ships Porter
(the default, giving the same stems as the old fast-stemmer gem) and Porter2
(the Snowball English stemmer, opt-in). The C implementation lives in
`ext/classifier_stemmer` and plain Ruby copies live in
`lib/classifier/stemmer/porter.rb` and `lib/classifier/stemmer/porter2.rb`.
Models record which stemmer their tokenizer uses and rebuild it on load.

Custom tokenizers are validated on save and load: the class must include
`Classifier::Tokenizer`, and loading looks the class up by name. A missing or
invalid class raises `Classifier::TokenizerError`. See [Tokenizers](tokenizers.md)
for the interface, thread-safety rules, and custom tokenizer examples.

## Native extensions and the pure Ruby path

Two C extensions ship with the gem:

- `ext/classifier/` defines `Classifier::Linalg::Vector` and
  `Classifier::Linalg::Matrix`: matrix multiplication, transpose, SVD,
  symmetric eigendecomposition, sparse gram, incremental SVD updates, batch
  projection, and the softmax SGD epoch used by logistic regression training.
- `ext/classifier_stemmer/` implements the Porter and Porter2 stemmers.

Both build during `gem install` and neither needs an external library. When the
linear algebra extension is not compiled or cannot load, the gem uses the pure
Ruby implementation in `lib/classifier/extensions/vector.rb` (`Matrix#SV_decomp`)
with a dense LSI index; when the stemmer extension is unavailable,
`lib/classifier/stemmer/` runs in plain Ruby. The results match and the Ruby
path is slower. `Classifier::LSI.backend` reports `:native` or `:ruby`, and
`NATIVE_VECTOR=true` forces the Ruby path in the test suite. The README quotes
5-50x faster LSI operations with the native extension. The gem has no runtime
dependency on a linear algebra library such as Numo or GSL.

## Persistence: JSON and Marshal

Every classifier saves and loads through the same API. The saved format is
JSON, which keeps a model readable and portable between Ruby versions. Model
JSON records the model type, its learned data, and, when set, the tokenizer
class name and config.

`Classifier::Storage::Base` defines four methods, `write`, `read`, `exists?`,
and `delete`. The gem ships `Classifier::Storage::File` and
`Classifier::Storage::Memory`; custom backends subclass `Storage::Base`. File
writes replace the file atomically where the platform allows it, and
`lib/classifier/locked_save.rb` coordinates threads that save or reload one
model. Models also track whether they have unsaved changes.

Every classifier supports `Marshal.dump` and `Marshal.load` in addition to
JSON. The docs recommend JSON and say to load a marshalled model only from a
source you trust: unlike JSON, a Marshal model stores the tokenizer object
itself. The Rails generator creates an application-side storage class that
keeps a model as JSON in a database row; the last write wins and there is no
locking. See [Persistence](persistence.md) for the API, the Rails section, and
custom backends.

## Streaming

Streaming reads one batch of lines at a time, so peak memory stays flat
regardless of corpus size. Each line is one document. `Streaming::LineReader`
groups lines into batches, `Streaming::MultiIO` reads several files or IO
objects in sequence while keeping only one file open, and
`Streaming::Progress` reports completed lines and, when the file size allows,
an estimate of the total. Bayes, Logistic Regression, k-Nearest Neighbors, and
LSI accept `train_from_stream`; TF-IDF accepts `fit_from_stream`; LSI also has
its own `add_batch` path and incremental mode. See [Streaming](streaming.md).

## Batch classification and Ractors

`Classifier::Bayes#classify_batch` and
`Classifier::LogisticRegression#classify_batch` return the labels `classify`
returns, in input order. With `parallel: true`, the batch runs in one of three
modes. On Ruby 4.0 and newer, a tokenizer that is Ractor-shareable and works in
a Ractor runs fully parallel, with workers tokenizing and scoring. Hybrid mode
covers the built-in pipeline (no `tokenizer:`), `Tokenizer::Default`,
`Tokenizer::NGram`, any tokenizer that cannot be shared, and every tokenizer on
Ruby 3.3 and 3.4: the calling Ractor tokenizes every text and the workers
score. The built-in stemmer (`Classifier::Stemmer`) runs only on the main
Ractor, and Regexp use in a non-main Ractor crashed in the project's tests on
Ruby 3.3 and 3.4. The batch runs serially on older Rubies or without a
usable Ractor, for fewer than 256 texts, when an element is not a String, for
an unfitted logistic regression, for a subclass that overrides `classify`, or
for a model or tokenizer holding a native `Classifier::Linalg` object. Every
mode returns the same output. See
[Batch classification](batch-classification.md).

## Contract-first verification

[ADR 0001](adr/0001-contract-first-verification.md) records the verification
approach: critical behavior is written as executable contracts at a small
number of seams, namely training counts and probability invariants, model
serialization and loading, and tokenization. Reviews check whether a contract,
schema, or public API boundary changed, whether the contracts still match the
requirement, and whether the harness and property suites passed.

Contracts are declared where they apply. The Z3 proof inventory covers 22
obligations across six files, with scalar contracts beside the math helpers
they check (`lib/classifier/bayes.rb`, `bayes/packed_layout_math.rb`,
`lsi/index_math.rb`, `knn/neighbor_math.rb`, `tfidf/term_math.rb`, and
`parallel_batch/partition_math.rb`). Runtime checkers for whole-model counts
and classifier outputs live in `lib/classifier/contracts.rb` and
`lib/classifier/contracts/`, outside the proved files because
`trustmark verify` requires every contract in a verified file to be provable.
Contracts run with property tests and resource budgets in development and CI.
Setting `CLASSIFIER_TRUSTMARK=1` before loading Classifier enables the
Trustmark runtime contracts in development and CI. In the default consumer
mode neither Trustmark nor Prism is required, the runtime checkers are not
loaded, and methods are not wrapped. Input validation and safety guards run in
every mode, with or without Trustmark.

Runtime checks and property tests are not proofs. The Z3 proofs cover the 22
listed scalar integer helpers in the project's proof inventory, and the
[formal verification reference](formal-verification.md) records what is proved
for each subsystem and what is not formally proved. A proof of a scalar helper
is not a proof of the entire classifier. Do not describe code as formally
verified unless a proof tool checked that specific property.

## Command line tools

`exe/classifier` and `exe/keywords` are small entry scripts over
`lib/classifier/cli.rb` and `lib/classifier/keywords/cli.rb`. They read and
write the same JSON model files as the library. The `classifier` command
covers training, classification, model information, LSI search and related
documents, and listing, pulling, and pushing registry models. The `keywords`
command fits a TF-IDF model and prints term scores. See [classifier](cli.md)
and [keywords](keywords.md).

## Tests and executable documentation

The examples in this reference are exercised by
`test/docs/documentation_test.rb`, which runs as part of `bundle exec rake test`
and fails when the docs claim something the code no longer does. The suite also
runs with `NATIVE_VECTOR=true` to compare the pure Ruby backend against the
native extension.
