# Changelog

## Unreleased

- The bundled `bin/summarize.rb` summary script now reads its input argument
  only as a local file and does not run commands passed as that argument. It
  prints a usage message and exits with a nonzero status when the file
  argument is missing.
- `benchmarks/resource_budget.rb --measure` no longer requires the caller to
  set `CLASSIFIER_TRUSTMARK=0`; it sets the variable itself before loading
  Classifier, overriding other values, and prints the raw measurements as
  JSON. It aborts with a diagnostic when Classifier was already loaded with
  contracts enabled.
- `benchmarks/resource_budget.rb` uses allocation ceilings calibrated for
  Ruby 3.4 on Linux when it runs in that environment. The Ruby 4.0.10
  ceilings are unchanged. Time ceilings stay the same on both.

## 3.4.3 - 2026-12-30

- `LICENSE` now contains the complete GNU LGPL 2.1 text, also in the gem. Before,
  it ended in the middle of section 14, and sections 15 and 16 (NO WARRANTY) were
  missing. The license itself did not change.

## 3.4.2 - 2026-12-30

- `LSI#search` now returns the document when the index has only one. Before, it
  raised `TypeError`. `LSI#proximity_norms_for_content` had the same defect, and
  now gives that document the score `1.0`.
- `add_batch`, `train_batch`, and `train_from_stream` on an incremental `LSI`
  now rebuild the index once, at the end, also when new documents add too many
  new words for an incremental update. Before, the rebuild ran in the middle of
  the batch, and with `auto_rebuild: false` the index was out of date after it.
- A `dup` or `clone` of an `LSI` that is made during a batch now follows its
  `auto_rebuild` setting again. Before, it never rebuilt its index
  automatically. A copy of a `KNN` that is made while documents are added or
  removed no longer stays `dirty?` after a `save`.
- A thread that is killed while it waits for the lock at the start or the end of
  an `LSI` batch no longer breaks the automatic rebuild of later batches. A
  thread that is killed in the same way while it adds or removes `KNN` documents
  no longer leaves the `KNN` `dirty?` when nothing changed, or after a `save`.
- `LSI` with the C extension can no longer raise `symmetric eigendecomposition did
  not converge` for an index with many equal or almost equal documents. This
  happened only with some compilers and compiler options.

## 3.4.1 - 2026-12-30

- `add_batch`, `train_batch`, and `train_from_stream` on an incremental `LSI`
  now rebuild the index once, at the end, when they replace documents that are
  already in the index. In 3.4.0 each replaced document caused a full rebuild.
- A `dup` or `clone` of a `TFIDF` that another thread makes during a `fit` no
  longer stays `dirty?` after a `save`. A copy of any classifier that is made
  during a `save` no longer stays `dirty?` after `reload!`, and its own `save`
  no longer waits until storage has the data of the original.
- `require 'classifier/streaming'` and `require 'classifier/locked_save'` work
  again without `require 'classifier'`. In 3.4.0 a custom classifier that used
  only one of these files raised `NameError` when it saved a checkpoint or its
  state.
- `TFIDF#fit` raises its own error again when another thread freezes the
  vectorizer during the `fit`. In 3.4.0 a `FrozenError` replaced that error, and
  the frozen vectorizer stayed `dirty?`.

## 3.4.0 - 2026-12-30

- `KNN` neighbors with a similarity of `Classifier::KNN::NOISE_SIMILARITY` (1e-9)
  or less no longer vote when another neighbor is similar to the text. Before,
  each of them had a full vote without `weighted: true`, so a text with one close
  example and two unrelated ones got the category of the unrelated ones.
  `classify_with_neighbors` still lists them in `neighbors`, but `votes` and
  `confidence` leave them out. When no neighbor is similar, all of them vote as
  before.
- Incremental `LSI` now works when `max_rank` is smaller than the rank of the
  built index. Before, after `add_item`, calls such as `classify` and
  `find_related` could raise `Vector sizes must match for dot product`. Every
  incremental `add_item` now updates the vectors of all indexed documents, so
  old and new documents stay comparable. `remove_item`, `reload`, and
  `add_item` for an item that already exists no longer continue from an
  outdated incremental state.
- `Bayes#reload` and `LogisticRegression#reload`, and their `reload!` methods,
  now keep `storage`. Before, they set it to `nil`, so the next `save` raised
  `ArgumentError` until you set `storage` again.
- `LogisticRegression#fit` no longer marks the model as saved. Before, `fit`
  cleared the dirty flag even though the fitted weights had never been written
  to storage, so `train`, `fit`, then `reload` could silently discard unsaved
  training. After `fit`, `dirty?` is true until you `save`, and `reload`
  raises `UnsavedChangesError` until then, matching `TFIDF#fit` and the other
  classifiers.
- `LSI` results with equal scores now have the same order on every platform.
  Before, the order depended on the sort function of the operating system, so
  `classify`, `vote`, `search`, and `find_related` could give different results
  on macOS and Linux, for example for a text without known words.
- Fix races between threads that share one classifier:
  - `reload` checks for unsaved changes again under the lock, so it no longer
    discards training that another thread adds while `reload` reads the storage.
  - `TFIDF#dirty?` is true while `fit` runs, so `reload` raises
    `UnsavedChangesError` during a `fit`.
  - `LogisticRegression#reload` and `#reload!` restore the model under its lock.
    Before, they replaced the lock, so other threads could use a model that was
    only partly restored.
  - `TFIDF#fit`, `TFIDF#transform`, `KNN#k=`, `KNN#weighted=`, and
    `LSI#enable_incremental_mode!` read or change the settings of the model
    under its lock.
- `save_checkpoint` no longer changes `storage` while it writes. A custom
  classifier that includes `Classifier::Streaming` and has its own `to_json` now
  gets a checkpoint with that JSON, and `save_checkpoint` does not call its
  `save` method. For other custom classifiers, it calls `save` on a copy.
- `LSI.new(max_rank: ...)` and `LSI#enable_incremental_mode!(max_rank: ...)`
  now raise `ArgumentError` for non-positive or non-integral values (such as
  `0`, `-1`, or `1.5`), instead of failing later with a matrix dimension error
  during incremental updates. Positive whole-number floats such as `2.0`
  continue to work as integers.
- `KNN#classify_with_neighbors` now clamps weighted confidence to `0.0..1.0`
  when all neighbors fall below `NOISE_SIMILARITY` and carry mixed-sign
  similarities.
- The native extension now trains `LogisticRegression` models with the same
  weights as pure Ruby on Apple Silicon. Before, the compiler combined some
  operations, and the last digits of the weights were different.
- `Timeout.timeout` and Ctrl-C now stop `Classifier::Linalg::Matrix#symmetric_eigen`
  sooner on large matrices. Before, one phase of the computation did not check
  for interrupts. That phase takes about a fifth of the total time, and other
  Ruby threads also waited until it finished.
- The packaged gem now declares its license as the valid SPDX identifier
  `LGPL-2.1-only` instead of the invalid `LGPL`. Before, every
  `gem build classifier.gemspec` run printed a license-identifier warning,
  and the metadata published to RubyGems carried the invalid identifier.
- Each GitHub release now has an SLSA provenance file for the `.gem`, named
  `classifier-X.Y.Z.gem.intoto.jsonl`. You can download both files from the
  release and check the gem with
  `gh attestation verify classifier-X.Y.Z.gem --repo cardmagic/classifier --bundle classifier-X.Y.Z.gem.intoto.jsonl`.
  The release notes on GitHub now come from this changelog. RubyGems publishing
  is unchanged.
- `SECURITY.md` explains how to report a vulnerability privately through
  GitHub and that security fixes are provided for the latest 3.x release
  line.
- The README opens with what the gem does, when to use it, and when not to
  use it, followed by install steps and a complete one-file spam-filter
  example you can save and run.
- The README has a new section that compares this gem with `classifier-reborn`
  and a hand-rolled Naive Bayes on the SMS Spam corpus. The gem summary on
  RubyGems now starts with what you can build with the gem.
- Fix the README FAQ "Do I need GSL for fast LSI?" so it no longer says
  `classifier-reborn` uses GSL, which you install separately. Its LSI
  backend tries Numo first, falls back to GSL only when it is installed,
  and finally to pure Ruby, so classifier-reborn also runs without GSL.
- Fix the README comparison table so the LSI Performance row no longer says
  other forks' LSI is pure Ruby or requires GSL. `classifier-reborn` tries
  Numo first, falls back to GSL only when it is installed, and finally to
  pure Ruby.
- The README shows one row of live project-health badges under the title:
  CI status, gem version, total downloads, license, and OpenSSF Scorecard.
- The README and the packed-inference guide now write measured ranges with
  plain hyphens, for example `0.26-0.42 ms`, instead of en dashes.
- `benchmarks/compare_naive_bayes.rb` compares three Naive Bayes
  implementations on the SMS Spam corpus: `Classifier::Bayes` from this
  repository's `lib/`, the `classifier-reborn` gem, and a hand-rolled model in
  `benchmarks/lib/handrolled_nb.rb`. Run it from `benchmarks/` after
  `bundle install`. It writes measured accuracy, timing, and size results to
  `benchmarks/results/`.
- `benchmarks/resource_budget.rb` measures allocations and wall time for
  `Classifier::Bayes` training and classification on a fixed synthetic corpus
  and exits 1 when a phase exceeds its calibrated ceiling. Run it from the
  repository root with
  `bundle exec ruby -Ilib benchmarks/resource_budget.rb` after
  `bundle exec rake compile`; `CLASSIFIER_TRUSTMARK=0 bundle exec ruby -Ilib
  benchmarks/resource_budget.rb --measure` prints the raw measurements as JSON.

## 3.3.0 - 2026-12-26

- `TFIDF` n-grams now honor `min_word_length`. Before, words in bigrams and
  longer n-grams were always filtered at 3 characters, so
  `TFIDF.new(ngram_range: [1, 2], min_word_length: 6)` still indexed
  `:quick_brown`, and `min_word_length: 2` dropped 2-character words. Refit
  saved `TFIDF` models that use n-grams and a `min_word_length` other than 3.
  Without a refit, `transform` can miss terms or return `{}`.
- `Bayes#classify` and `#classifications` can use a cached native scoring
  table for repeated classification. To turn it on, add the optional
  `packed_arena` gem to your Gemfile with `bundle add packed_arena`. Without
  the gem, Bayes uses the Ruby scorer as before. Scores, labels, and saved
  model formats are the same in both cases. For an independent read-only
  snapshot, use `Bayes#packed_inference`, which needs the gem. See the packed
  inference guide for the platforms and the memory use.
- `Classifier::TFIDF#save` and `#save_to_file` now serialize snapshots and
  writes the way `Bayes`, `LSI`, `LogisticRegression`, and `KNN` already did:
  the JSON snapshot is built under the classifier lock and saves take a save
  lock, so a `fit` that lands while a save is writing can no longer be marked
  saved and silently lost on the next `#reload`, and an older snapshot can no
  longer overwrite a newer one. `#dirty?` now also returns `true` while a save
  is in flight, and `#reload` refuses during that window.
- `LSI#highest_relative_content(0)` now returns `[]`, and `String#summary(0)`
  and `String#paragraph_summary(0)` now return `""`. Before, a count of 0
  returned every indexed item, sentence, or paragraph.
- `LSI#highest_relative_content`, `String#summary`, and
  `String#paragraph_summary` now raise `ArgumentError` for a negative count.
  Before, a negative count dropped items from the end of the result. Pass 0 or
  more.
- `TFIDF` models saved with `Marshal` before the `min_word_length` option
  existed now load with `Classifier.config.min_word_length`. Before,
  `transform` raised `ArgumentError` on these models.
- `Classifier::Storage::File#write` now replaces the model file atomically:
  data is written to a temp file in the same directory and renamed into
  place, so a process crash mid-write or a concurrent reader can no longer
  observe a half-written model file, and a failed write leaves the previous
  file intact instead of truncating it. The permissions, owner, and group of
  an existing file are preserved, and a symlinked path still updates the file
  that the link points to. Where a temp file or a rename is not possible, such
  as in a read-only directory or for a single-file bind mount, the file is
  written in place as before.
- `Evaluation.cross_validate` now raises `ArgumentError` when examples include a
  nil gold label. Before, nil-labeled rows were accepted, and a model that
  abstained (returned `nil`) was counted correct on those rows, inflating
  accuracy and adding a `nil` key to `per_class_f1`.
- `Bayes#untrain` no longer lets a category's document count go below 0.
  Untraining a category more times than it was trained used to store a
  negative count, which made `classify` raise even after another category
  was trained. Extra `untrain` calls on a category with no training left
  are now a no-op for the document count.
- Long-running `Classifier::Linalg::Matrix` computations can now be
  interrupted with `Timeout.timeout`: `symmetric_eigen`, `svd`, and
  `sparse_gram` check for pending interrupts during their loops, so
  `Timeout::Error` is raised instead of the call running to completion.
  `sparse_gram` also rejects term indexes above `2**24 - 1` (16,777,215)
  with `ArgumentError`; before, a single huge index was accepted and
  reserved hundreds of megabytes of work buffers.
- Document in `docs/lsi.md` that `Classifier::LSI#add` converts keyword
  categories to Strings, while `Classifier::LSI#add_item` stores the category
  exactly as passed (a Symbol stays a Symbol), so `classify` and
  `classify_with_confidence` return the category in that stored form.
- The Claude Code skill in `skills/classifier/SKILL.md` now opens with YAML
  frontmatter (name and trigger description) so coding agents discover and
  load it, and it adds a Ruby library quickstart covering
  `Classifier::Bayes`, `Classifier::LogisticRegression`, `Classifier::LSI`,
  `Classifier::KNN`, `Classifier::TFIDF`, `Classifier::Storage::File`, the
  Rails `classifier:install` generator, and the `keywords` command. The Ruby
  quickstart examples are executed by the documentation tests, so CI catches
  drift between the skill and the library.

## 3.2.1 - 2026-12-13

- `Bayes#train_batch` and `Bayes#train_from_stream` now stop with
  `ArgumentError: No such category` when another thread removes the category
  between batches. Before, training crashed with `NoMethodError` and left a
  count behind for the removed category, which skewed later classifications.
- `save` and `save_to_file` on `Bayes`, `LogisticRegression`, `LSI` and `KNN`
  no longer mark the model saved when training lands while the write is
  running. Before, that training was left out of the saved file but the model
  reported `dirty? == false`, so `reload` threw it away without warning. A
  write that raises now leaves the model unsaved as well. Two saves of one
  model from different threads now run one after the other, so an older
  snapshot can no longer overwrite a newer one, and `reload` refuses while a
  save is still writing.
- `to_json` and `as_json` on those classes now take the model's lock. Before,
  saving a `Bayes` model while another thread trained it could raise
  "can't add a new key into hash during iteration" in the training thread.
- Overlapping `LSI#add_batch` and `LSI#train_from_stream` calls from two
  threads no longer leave `auto_rebuild` switched off. The index is rebuilt
  once, when the last batch finishes, also when an item is removed during the
  batch.
- Transposing, multiplying or taking the SVD of a native matrix with no rows
  or no columns now returns at once, however long its other side is. Before, a
  build without `-O3` (such as `rake coverage:compile`) counted through every
  row: about 5 seconds for 2**32 rows, and no end in sight for 2**61. The
  `-O3` build that ships was not affected.

## 3.2.0 - 2026-12-13

- Classifier no longer depends on the fast-stemmer gem. Its Porter stemmer is
  now part of classifier's own C extension, with a pure-Ruby copy used when the
  extension is not compiled. Stems are the same as before, so trained and saved
  models need no change. `String#stem` and `Stemmer.stem_word` still work.
  The copy fixes a one-byte read before the start of the word for "ion" and
  for words such as "ies", and stems a long run of y's in linear time: a word
  of 100,000 y's took about 7 seconds before.
- Add Porter2, the Snowball English stemmer, as an option:
  `Classifier::Tokenizer::Default.new(stemmer: :porter2)`, or
  `Classifier::Stemmer.porter2(word)` for one word. Porter stays the default.
  Porter2 gives different terms, so retrain a model to switch it to Porter2.
- Fix two crashes in the native backend. `Classifier::Linalg::Matrix#*` now
  raises `ArgumentError` ("Matrix dimensions are too large: R x C") when the
  result would have more elements than fit in memory, for example
  `Matrix.zeros(2**32, 0) * Matrix.zeros(0, 2**32)`. Before, it wrote past the
  end of the result's buffer and crashed the process. A
  `Classifier::Linalg::Vector` or `Classifier::Linalg::Matrix` left behind by
  a failed allocation (still reachable through `ObjectSpace`) now raises
  `TypeError` ("uninitialized Classifier::Linalg::Vector") when you call a
  method on it, instead of crashing the process.

## 3.1.0 - 2026-12-12

- Add `rails generate classifier:install` for Rails 7.2 and later. It creates a
  migration, a `TrainedClassifier` model, and a `ClassifierStorage` class in
  your app, so every process can save and load a trained model from the app's
  database: `Classifier::Bayes.load(storage: ClassifierStorage.new(key: "spam"))`.
  The gem does not depend on Rails, and `require "classifier"` loads no Rails
  code.
- Fix `Classifier::Bayes` on a model that has categories but no training
  documents (new, emptied with `untrain`, or reset with `remove_category`
  and `add_category`). `classify` and `classifications` now raise
  `Classifier::NotFittedError` ("Bayes classifier has no training data.
  Train at least one document."), and so does `classify_batch` for a batch
  with at least one text. Before, `classifications` returned `NaN`
  for every category, `classify` raised `ArgumentError: comparison of Float
  with NaN failed` with two or more categories, and a single-category model
  returned its category. `NotFittedError` is a `Classifier::Error`, so
  `rescue Classifier::Error` or a bare `rescue` catches it. The `classifier`
  command prints the new message and exits with status 1 for an untrained
  Bayes model file. Results for a model with at least one training document
  do not change.
- Fix `Classifier::LSI` hanging forever on the native backend when the
  index has no indexable terms, for example two or more documents made only
  of skip words, words under 3 letters, punctuation, or whitespace.
  `add`, `build_index`, and `LSI.new(incremental: true)` now return, and
  the index ends in the same state as on the pure-Ruby backend.
  `Classifier::Linalg::Matrix#SV_decomp` on a matrix with no rows or no
  columns now returns empty singular values instead of hanging.
- The native backend now raises `ArgumentError` with a clear message for a
  negative, too-large, or mismatched size. `Classifier::Linalg::Matrix.zeros`
  rejects a negative dimension ("Matrix.zeros dimensions must be
  non-negative") and a total size that is too large ("Matrix.zeros
  dimensions are too large"). Before, `Matrix.zeros(-1, 0)` and
  `Matrix.zeros(2**32, 2**32)` returned a matrix with a wrong size.
  `Classifier::Linalg::Vector.alloc(-1)` now says "Vector.alloc size must be
  non-negative". `Classifier::Linalg::Matrix#incremental_svd_update` checks
  its vector lengths first, for example "new_vector size (1) must equal row
  count (4)". Valid sizes give the same results as before.
- Fix a memory leak in the native backend when a `Classifier::Linalg` call
  raises or a block leaves with `break`. Before, each failed call kept its
  memory until the process ended. For example, 20,000 calls of
  `Vector.alloc([1.0] * 2000 + ["x"])` that raise `TypeError` added about
  320 MB. `Vector.alloc`, `Matrix.alloc`, `Matrix.diag`, `Vector#collect`,
  `Matrix#batch_project`, `Matrix#incremental_svd_update`, and
  `Matrix#SV_decomp` now release their memory when they raise or when the
  `collect` block leaves with `break`. Error classes, messages, and results do not change.
- Document in `docs/lsi.md` that `Classifier::LSI#classify` returns a
  category when every vote is 0 (text with no known terms, only skip words,
  or an empty string), while `classify_with_confidence` returns
  `[nil, nil]` for the same text. Use `classify_with_confidence` to detect
  "no match", except on a one-item index, which always returns its own
  category with confidence 1.0. Tests pin both behaviors. `classify` itself
  does not change.
- Correct the "Persistence" row of the README comparison table. The gem
  ships two storage backends, `Classifier::Storage::File` and
  `Classifier::Storage::Memory`. Redis, S3, and SQL backends do not ship;
  write them as subclasses of `Classifier::Storage::Base`, as
  `docs/persistence.md` shows. The storage API does not change.
- Show the output of `Classifier::LSI#find_related` in the "Related
  documents" example in `docs/lsi.md`:
  `lsi.find_related("dog puppy canine bark fetch", 1)` returns
  `["cat kitten feline meow purr"]`. A test now pins the full ordered output
  of this example and of `lsi.search("puppy", 2)`. LSI behavior does not
  change.
- Add `Classifier::Evaluation.cross_validate`, a stratified k-fold helper
  that shows how much accuracy, macro-F1, and F1 for each label change from
  fold to fold. A block trains a new model for each fold, so it works with
  `Classifier::Bayes`, `Classifier::LogisticRegression`, `Classifier::LSI`,
  and `Classifier::KNN`. See `docs/evaluation.md`.
- Fix `Classifier::LSI.new(incremental: true)` raising
  `ExceptionForMatrix::ErrDimensionMismatch` from `classify`,
  `classify_with_confidence`, and `search` when the index has no indexable
  terms (for example, documents made only of skip words) and the query is
  not an indexed item. These calls now return the same results as an index
  built without `incremental: true`.
- Fix `Classifier::LSI.new(incremental: true)` for queries that are not
  indexed items. `classify`, `classify_with_confidence`, and `search` raised
  `ArgumentError` on the native backend and
  `ExceptionForMatrix::ErrDimensionMismatch` on the pure Ruby backend.
  Incremental mode now gives the same labels and search order as an index
  without `incremental: true`, also when the index has more documents than
  terms. `highest_ranked_stems` also returns the correct stems after an
  incremental update. After an incremental update, a `Marshal` copy of the
  index and an index after `disable_incremental_mode!` also answer these
  queries.
- Fix `Classifier::Linalg::Matrix#SV_decomp` on the native backend. It
  returned wrong singular values and a U matrix that was not orthonormal.
  It now returns the same singular values as the pure Ruby backend.
- Raise `TypeError` for arguments of the wrong type in the native
  `Classifier::Linalg` classes. `Matrix.alloc` raises when its argument or a
  row is not an Array, for example `Matrix.alloc([[1, 2], 3])`
  ("Matrix.alloc expects an Array of rows (got Integer for row 1)").
  `Matrix._load` raises when the loaded data is not an Array of rows, and
  `Vector._load` raises when it is not an Array. Before, these calls could
  stop the Ruby process or raise an unrelated error. Ragged rows still
  raise `ArgumentError`, and valid input does not change. The pure-Ruby
  backend does not change.
- Start each of the five README "Quick Start" examples (Bayesian, Logistic
  Regression, LSI, k-Nearest Neighbors, and TF-IDF) with
  `require "classifier"`. Each example now runs as written when you copy it
  into a Ruby file. Before, each example stopped with
  `NameError: uninitialized constant Classifier`. The library does not change.
- Correct the 3.0.0 release date in this changelog from 2026-12-08 to
  2026-12-09, the date of the `v3.0.0` tag and of the RubyGems release.
- `Classifier::Linalg::Matrix#scaled_rows` on the native backend now
  converts each row index to an Integer one time, before the bounds check.
  Before, it called `to_int` two times for an index object that is not an
  Integer, so an index whose `to_int` gives different answers could pass
  the bounds check with one answer and select its row with another. Now the
  first answer is used for both the bounds check and the row. Results and
  errors for other input do not change.

## 3.0.0 - 2026-12-09

- **Breaking:** requires Ruby 3.3+ (drops 3.2). The gem no longer installs
  on Ruby 3.2. Callers still on 3.2 should upgrade Ruby, or stay on
  classifier 2.7.2 until they can.
- **Breaking:** `Classifier::LogisticRegression` now trains and scores on
  log-normalized features by default: each document becomes a vector of
  `log(1 + count)` values scaled to length 1. `classify`, `probabilities`,
  `classifications`, and `weights` return different values than 2.7.2 for
  the same training data. Callers who need the 2.7.2 results must create
  the classifier with `feature_scaling: :counts`, which trains the same
  weights as 2.7.2 for the same options, data, and random seed:

  ```ruby
  Classifier::LogisticRegression.new(:spam, :ham, feature_scaling: :counts)
  ```

  `to_json` and Marshal save `feature_scaling`. Models saved by 2.7.2 load
  as `:counts` and score exactly as before, also when trained and fitted
  again. Loading an unknown `feature_scaling` raises `ArgumentError`. The
  default `learning_rate`, `regularization`, `max_iterations`, and
  `tolerance` are unchanged. On the G4 benchmarks, 20 Newsgroups accuracy
  rose from 0.5956 to 0.7962 and macro-F1 from 0.5781 to 0.7889; SMS Spam
  accuracy went from 0.9749 to 0.9767 and spam F1 from 0.8971 to 0.9044.
- Add a `tokenizer:` option to `Classifier::Bayes`,
  `Classifier::LogisticRegression`, `Classifier::LSI`, `Classifier::KNN`,
  and `Classifier::TFIDF`, so you can classify on word n-grams, on your
  own terms, or on Japanese and Chinese text with a segmenter gem you
  choose. A tokenizer includes the new `Classifier::Tokenizer` module and
  defines `tokenize`. Two come built in: `Classifier::Tokenizer::Default`
  (the existing pipeline, with settings) and `Classifier::Tokenizer::NGram`.
  Models save the tokenizer's class and settings, and saving or loading
  raises the new `Classifier::TokenizerError` instead of falling back to
  the default. Default behavior is unchanged: without `tokenizer:`, every
  classifier tokenizes, scores, and saves exactly as before, and existing
  saved models load as before. See `docs/tokenizers.md`.
- Add `classify_batch(texts, parallel: false, workers: nil)` to
  `Classifier::Bayes` and `Classifier::LogisticRegression`. It returns the
  labels `classify` returns, one per text, in input order. With
  `parallel: true` on Ruby 3.3 or newer, batches of 256 or more texts are
  spread across Ractors, and the result is still exactly that of `classify`.
  The built-in stemming pipeline tokenizes in the calling Ractor while workers
  score (hybrid). On Ruby 4.0 and newer, a Ractor-shareable tokenizer runs in
  the workers too (full parallel). The default, `parallel: false`, never
  creates a Ractor. This is a deliberate deviation from issue #237, which
  gated full parallel to Ruby 3.3: Regexp matching in a non-main Ractor
  crashed Ruby 3.3 and 3.4 in testing, so on those versions a shareable
  tokenizer also runs hybrid and no Regexp runs in a worker. See
  [docs/batch-classification.md](docs/batch-classification.md).
- `Classifier::LogisticRegression#fit` is much faster. With the native
  extension each training pass runs in C; without it, `fit` still avoids
  the per-word hash lookups of 2.7.2. Training on the 11,314 20 Newsgroups
  posts took 16.77 s with the native extension and 396.49 s without it,
  against 1,834.88 s with 2.7.2.
- **Breaking:** `Classifier::LSI#classify`, `#vote`, and
  `#classify_with_confidence` now vote with the 3 indexed items nearest
  by cosine similarity (`Classifier::LSI::DEFAULT_VOTE_NEIGHBORS`).
  Before, every item in the top 30% of the index added its raw
  similarity, so the category with the most items usually won. On an
  unchanged index, `classify` can return a different category, `vote`
  returns at most 3 items' worth of votes, and `classify_with_confidence`
  reports a different share. The method signatures and the default
  `cutoff` of `0.30` are unchanged, and `cutoff` still caps how many
  items can vote. Callers who need the old results must create the index
  with `Classifier::LSI.new(vote: :sum)`; `vote_neighbors: 10` counts
  more items. Both settings are saved by `to_json`, and an index saved by
  2.7.2 loads with the new rule. On the G4 benchmarks with full training
  splits, SMS Spam spam F1 rose from 0.3388 to 0.8409 and 20 Newsgroups
  accuracy from 0.2616 to 0.6413.
- **Breaking:** `Classifier::LSI` on the native backend so that `build_index`
  keeps the largest singular directions. The old native SVD did not converge,
  so it kept an arbitrary subspace. Native scores, `classify` results,
  `singular_values`, and `highest_ranked_stems` change, and they now match
  the pure Ruby backend. `Classifier::KNN`, which ranks neighbors through
  LSI, can also return different results. No option restores the old native
  SVD. Loading an LSI index from JSON rebuilds it with the new SVD. A
  Marshal dump of an LSI index keeps the vectors it stored, so call
  `build_index(force: true)` on that index to rebuild it with the new SVD.
- Make `Classifier::LSI#build_index` on the native backend usable on large
  corpora. It no longer builds a dense term-by-document matrix or stores a
  vocabulary-sized vector for each item. Training on 1,000 SMS Spam
  messages took 0.72 s with 64 MB peak memory, against 139 s and 241 MB
  with 2.7.2. All 4,460 training messages took 50 s with 695 MB peak
  memory, and all 11,314 20 Newsgroups training posts took 41 minutes with
  4.3 GB. Incremental mode and the pure Ruby backend keep the old dense
  path.
- Fix `Classifier::LSI` query tokenization so `classify`, `vote`,
  `search`, `find_related`, and `proximity_array_for_content` use
  the model's `min_word_length`, not the method default of 3. A
  model built with `min_word_length: 1` or `2` no longer drops
  short query terms that it kept in the index. `KNN` shares this
  path when its inner LSI has a non-default minimum.
- Fix the custom storage contract in `docs/persistence.md`. The
  example used `write(key, data)`, `read(key)`, `exists?(key)`,
  and `delete(key)`, which raises `ArgumentError` on `save`. The
  real API is `write(data)`, `read`, `exists?`, and `delete`, with
  the key chosen at initialize.
- Fix `reload` and `reload!` in `docs/persistence.md` and the
  `UnsavedChangesError` row in `docs/configuration.md`. `reload`
  raises `UnsavedChangesError` when the model is dirty and leaves
  those changes in place. `reload!` discards them. Both raise
  `StorageError` when no stored model exists. The docs had the
  two methods backwards and pinned the dirty error on `reload!`.
- Fix `Classifier::TFIDF#reload` and `#reload!` so they restore
  `min_word_length` from saved JSON, the same way `from_json`
  does. A default `TFIDF.new` that reloads a model fitted with a
  non-default minimum no longer tokenizes `transform` with 3.
  JSON written before this field existed still loads with
  `Classifier.config.min_word_length`.
- Fix `Bayes#train` and `Bayes#untrain` so an unknown category
  raises `ArgumentError, "No such category: ..."`, the same
  message as the batch path, before any state changes. A typo
  used to raise `NoMethodError` after recording a phantom
  category count and marking the model dirty, or to record that
  count with no error when the text had no words above
  `min_word_length`.
- Fix the README FAQ "Is classifier or classifier-reborn more
  actively maintained?" so it no longer names 2.7.0 as the latest
  release. It points to the RubyGems page and `CHANGELOG.md` for
  the current version. The same answer now gives classifier-reborn's
  last commit as 2022-10-04, not the repository's `pushed_at` of
  2024-05-27.
- Fix the `LogisticRegression#fit` comment. `classify` and
  `probabilities` raise `NotFittedError` until you call `fit` after
  training. They do not fit automatically. `weights` and Marshal
  serialization still call `fit` when needed.
- Note in the README `keywords` section that the `0.58` scores assume
  a fitted corpus in which those three terms have equal document
  frequency, so a reader can reproduce the example.
- Add a `--calibration` option to the benchmark script
  `benchmarks/run.rb`. It reports the expected calibration error (ECE),
  the multiclass Brier score, and a 10-bin reliability table for each
  algorithm on the held-out test set. Bayes uses the softmax of
  `Classifier::Bayes#classifications`, and logistic regression uses
  `Classifier::LogisticRegression#probabilities`. LSI uses each
  category's share of `Classifier::LSI#vote`, which is not a
  probability. The results go to files whose names end in
  `-calibration`. Without the option, the output and the file names do
  not change. The gem does not change. See `benchmarks/README.md`:

  ```bash
  cd benchmarks
  bundle exec ruby run.rb --load-checkout --calibration
  ```

## 2.7.2 - 2026-11-30

- Fix LSI and KNN JSON save/load so `min_word_length` is preserved.
  Models trained with a non-default minimum no longer tokenize new
  items with the config default after reload. JSON written before
  this change still loads, and uses the current config default.

## 2.7.1 - 2026-11-30

- Fix `Bayes#add_category` so a second call for an existing category
  keeps that category's word counts. `classifier train positive` can
  be run more than once against the same model file, including with
  `POSITIVE` or `Positive`, and earlier words stay in the saved model.
- Fix `classifier info` so a trained KNN model reports its document
  count from `KNN#items` instead of always printing `"documents": 0`.

## 2.7.0 - 2026-08-15

- Add a `keywords` executable for TF-IDF keyword extraction. `keywords fit`
  builds a vocabulary from files or standard input, `keywords extract` reads a
  file, `keywords info` prints model statistics, and a bare text argument
  transforms that text. The command prints `term:score` pairs and maps stems
  back to whole words, so `keywords "Ruby is elegant"` prints
  `elegant:0.61 ruby:0.61`. Options set the model path, the top-N terms, quiet
  mode, `--min-df`, `--max-df`, and `--ngram`. Usage errors exit 2 and other
  errors exit 1. The gem now installs two executables, `classifier` and
  `keywords`.
- Treat each line as a separate document during `keywords fit`. The document
  count controls the inverse document frequency, so a file with many lines
  contributes many documents.
- Add `Classifier::Streaming::MultiIO`. It reads several IO objects or file
  paths as one sequential stream. It opens and closes each path one at a time,
  so a corpus larger than the file descriptor limit still fits.
- Add `String#stem_to_word_hash`. It maps each stemmed root to the most
  frequent original word in the text.
- Add the `min_df` and `max_df` readers to `Classifier::TFIDF`.
- Accept a `MultiIO` in `TFIDF#fit_from_stream` and `Streaming::LineReader`.
- Fix `Marshal` support in `Classifier::Bayes`. The dump left out
  `min_word_length`, so the restored classifier raised
  `ArgumentError: comparison of Integer with nil failed` on its first
  `classify`. A dump written by an older version still loads, and takes the
  configured default.
- Fix `LSI#highest_relative_content`, which returned an Enumerator rather than
  the documented array of documents.
- Fix `LSI#highest_ranked_stems`, which repeated one stem when the document
  vector held equal weights. It looked up each weight by value, so tied weights
  all resolved to the same index.
- Add a `docs/` reference for the command line tools, each classifier,
  persistence, streaming, and configuration.

## 2.6.0 - 2026-06-25

- Add a `--search` flag to the command line tool to filter local models.
- Add a model detail view to the command line tool.
- Read model information in advance when the tool lists local models.

## 2.5.0 - 2026-06-01

- Accept keyword arguments in `train_from_stream`.

## 2.4.0 - 2026-05-19

- Make `min_word_length` configurable, so a caller can keep or drop short
  words during tokenization.
- Add a Claude Code plugin with a skill and slash commands.

## 2.3.2 - 2026-01-01

- Force UTF-8 encoding on the HTTP response body, so a remote model loads
  under any locale.

## 2.3.1 - 2026-01-01

- Force UTF-8 encoding when the locale is not UTF-8. Model data and user input
  no longer raise an encoding error.

## 2.3.0 - 2025-12-31

- Add a `classifier` executable with a model registry. The tool trains,
  classifies, and manages saved models from the shell.
- Fix the examples and the broken links in the README.
- Add Dependabot for automated dependency updates.

## 2.2.0 - 2025-12-29

- **Breaking:** set `required_ruby_version` to `>= 3.1`. Older Ruby versions
  are no longer supported.
- Add a k-Nearest Neighbors classifier.
- Add a Logistic Regression classifier.
- Add a TF-IDF vectorizer.
- Add streaming training and incremental SVD, so a corpus larger than memory
  can train a model.
- Add a hash-style API to add items to LSI.
- Add keyword arguments to `Bayes#train` and `Bayes#untrain`.
- Accept an array of categories in the classifier constructor.
- Fix the sentence and paragraph splits in `Summary`.
- Add property-based tests for the probabilistic invariants.

## 2.1.0 - 2025-12-28

- Replace the optional GSL dependency with a bundled C extension for LSI. The
  extension has no external dependency and falls back to pure Ruby.
- Add pluggable persistence backends through a storage API.
- Add `save` and `load` methods for classifier persistence.
- Add thread safety to the Bayes and LSI classifiers.
- Expose the LSI tuning parameters, with validation and an introspection API.
- Cache the expensive computations in the Bayes classifier.

## 2.0.0 - 2025-12-27

- **Breaking:** replace the fixed 0.1 constant in the Bayes classifier with
  add-one (Laplace) smoothing, where
  `P(word|category) = (count + 1) / (total + vocabulary_size)`. The smoothing
  now scales with the vocabulary size and applies to seen and unseen words
  alike. Classification scores change as a result.
- Fix an LSI dimension mismatch in the pure Ruby SVD.
- Fix the numerical stability of the SVD implementation.
- Replace the separate RBS files with inline annotations.
- Add a GitHub Actions workflow that publishes the gem on a version tag.
- Add an LSI benchmark that compares GSL against pure Ruby.
- Add RuboCop and SimpleCov.

## 1.4.4 - 2024-07-31

- Improve the scaling of the LSI content node.

## 1.4.3 - 2024-07-31

- Require `set` and use the explicit `::Set` namespace.
- Refactor `prepare_category_name`.

## 1.4.2 - 2024-07-31

- Fix the word count when `remove_category` runs.
- Add the `mutex_m` dependency and update the `fast-stemmer` version.

## 1.4.1 - 2024-07-31

- Add `remove_category` to the Bayes classifier.

## 1.4.0 - 2024-07-31

- Add `classify_with_confidence` to the LSI classifier.
- Require `mathn` only for Ruby 2.5 and later, and add `cmath` for Ruby 2.7
  and later.
- Silence the warnings about an uninitialized `$GSL`, and correct the rb-gsl
  URL hint.
- Package the test files in the gem.
- Add a Gemfile.lock.

## 1.3.5 - 2018-04-17

- Use Minitest for the test suite.
- Add the `mathn` dependency, which Ruby 2.5.0 removed.
- Make the gem installable through Bundler and a git remote.
- Fix the gemspec and the unit tests.

## 1.3.4 - 2013-12-31

- Use a prior in the Bayes classifier.
- Change the skip word list from an array to a set.
- Reduce the number of regular expression matches during tokenization.
- Stem only the words that the tokenizer keeps.
- Default the word hash values to 0.
- Add a gemspec, a README, and Travis CI.

## 1.3.3 - 2010-07-06

- Use fast-stemmer for the Porter stemmer.
- Check `$GSL` before a call to `Matrix.diag`, so the code uses `GSL::Matrix`.

## 1.3.2 - 2010-07-06

- Fix the reported issue #1.

## 1.3.1 and earlier

Versions 1.0 through 1.3.1 reached RubyGems on 2009-07-25. The git history
before 2010 is too sparse to attribute each change to one of these versions.
