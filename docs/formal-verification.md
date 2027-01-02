# Formal verification and executable contracts

Classifier uses [Trustmark](https://github.com/cardmagic/trustmark) 0.2 for
development-only runtime contracts and bounded Z3 source verification. Normal
`gem install classifier` does **not** install `trustmark` or `trustmark-runtime`,
does not load Prism or Z3, and does not wrap methods in runtime checks.
Contract declarations are inert on library load unless explicitly opted in.

## Integration and isolation

Classifier retains a small local adapter (`Classifier::Trustmark` in
`lib/classifier/contracts.rb`) rather than taking a runtime dependency on
`trustmark-runtime` directly:

- **Consumer mode (default, `CLASSIFIER_TRUSTMARK` unset or `'0'`)**: neither
  `trustmark` nor `trustmark-runtime` nor `prism` is required; `#contract` is a
  no-op; the runtime checker files under `lib/classifier/contracts/` are not
  loaded; and every method stays unwrapped. An application that independently
  requires `trustmark` or enables `trustmark-runtime` (`Trustmark.enable!`)
  before or after requiring `classifier` does **not** enable Classifier's
  internal checks.
- **Development/CI checked mode (`CLASSIFIER_TRUSTMARK=1` set before loading
  Classifier)**: requires only `trustmark/runtime` (leaving Prism and
  `Trustmark::Verifier` unloaded during ordinary runtime and test runs), calls
  `::Trustmark.enable!` so Classifier's contracts and any subsequent host
  `require 'trustmark'` remain active, and installs real Trustmark wrappers on
  contracted helpers and runtime checkers. Because Trustmark 0.2's runtime
  toggle is process-global, checked mode enables `::Trustmark` globally while
  default consumer mode never requires or touches `::Trustmark`.
- **Always-on production guards**: input validation and safety guards
  (`validate_k!`, `validate_df!`, `validate_ngram_range!`, `validate_cutoff!`,
  `validate_feature_scaling`, `NotFittedError`, `UnsavedChangesError`,
  `workers` validation, atomic `Storage::File` writes) remain ordinary Ruby
  guards that run in every mode.

## Coverage summary by subsystem

A proof of a scalar integer helper is not a proof of the entire classifier.
The table below distinguishes what is proved with Z3, what is enforced by
runtime contracts under `CLASSIFIER_TRUSTMARK=1`, what is tested with
randomized properties and differential suites, and what is not formally proved.

| Subsystem | Z3-proved integer helpers | Runtime contracts (`CLASSIFIER_TRUSTMARK=1`) | Property & differential tests | Not formally proved |
| --- | --- | --- | --- | --- |
| **Bayes** | `increment_document_count`, `decrement_document_count`, `removable_word_count`, `decrement_word_total`, `effective_vocab_size` | Whole-model count conservation, train/batch/untrain/category before-after transitions, cache invalidation, log-probability score bounds (skipping legacy inconsistent models) | Rantly count/reversibility sequences, large counts, Unicode, over-untraining, PackedArena present vs absent parity, JSON/Marshal round-trips | Floating-point log probabilities, tokenization, mutex locks, PackedArena Rust code |
| **PackedInference** | `positive_row_width`, `packed_row_width`, `packed_row_capacity`, `packed_padding_count` | Finite/nonpositive/-Infinity score contract on packed scoring | Exact score/label parity vs Ruby scorer and fallback on `LoadError` | Native arena layout and FFI memory safety |
| **LogisticRegression** | *(none)* | Train/batch/category/fit before-after transitions, weight and bias dimension/finiteness checks, finite logits, normalized probabilities (sum within `1e-9`), deterministic winner | Rantly properties against independent scaling/logit/softmax oracle (`:log_normalized` and `:counts`), native vs Ruby parity (`1e-9`), JSON/Marshal round-trips | SGD convergence, floating-point arithmetic, C extension loops |
| **KNN** | `neighbor_result_limit`, `release_in_flight_count` | Positive `k`, bounded neighbor count, non-increasing finite similarities, query exclusion, `NOISE_SIMILARITY` vote filtering, deterministic tie-breaking, confidence bounds | Rantly properties against independent neighbor/vote oracle (weighted & unweighted), invalid `k` non-mutation, native vs Ruby parity (`1e-6`), JSON/Marshal round-trips | Cosine/LSI similarity math, floating-point tie sensitivity |
| **LSI & IncrementalSVD** | `max_svd_rank`, `positive_cutoff_count`, `bounded_cutoff_index`, `effective_vote_window`, `bounded_vote_limit`, `truncated_rank` | Item add/remove version/dirty transitions, post-build finite non-negative descending singular values, rank bounds, matrix/vector dimension consistency, incremental update & >20% vocabulary fallback, descending finite proximity | Rantly lifecycle properties (standard & incremental, including remove-then-add), empty-vocabulary edge cases, native vs Ruby singular-value/proximity/label parity (`1e-6` on unique subspaces), JSON/Marshal round-trips | Jacobi SVD / eigensolver convergence, floating-point orthogonality, rank-preserving basis rotation reprojection at `max_rank`, C extension |
| **TFIDF** | `ngram_window_count` | Fit transition (document-frequency bounds, vocabulary/IDF key and index consistency, exact smoothed IDF formula within `1e-12`), transform L2 normalization (unit norm within `1e-9`, empty vector `{}`) | Rantly properties against independent DF/IDF/L2 oracle (Integer & Float `min_df`/`max_df`, unigrams & n-grams, `sublinear_tf`), invalid input non-mutation, JSON/Marshal round-trips | Floating-point log/sqrt rounding, tokenization |
| **Shared storage, streaming & ParallelBatch** | `positive_worker_count`, `clamped_default_workers`, `bounded_worker_count`, `slice_end_index` | `ParallelBatch` result length/type/mode, `LockedSave` saving-flag release and dirty preservation on failure, `Streaming#save_checkpoint` storage restoration | Atomic `Storage::File` writes (no leftover temp files), failed-save and corrupt-reload non-mutation, checkpoint lifecycle, serial vs hybrid vs full Ractor parity across boundary worker counts | OS rename atomicity, filesystem semantics, Ruby Ractor scheduler |

## Z3 proof inventory (22 obligations across 6 files)

`bundle exec rake test:proofs` runs `trustmark verify` with an exact
`--expect OWNER#METHOD` inventory across all six production source files and
fails on any missing, extra, vacuous, unsupported, counterexample, unknown, or
timed-out obligation:

1. `lib/classifier/bayes.rb`:
   - `Classifier::Bayes#increment_document_count`
   - `Classifier::Bayes#decrement_document_count`
   - `Classifier::Bayes#removable_word_count`
   - `Classifier::Bayes#decrement_word_total`
   - `Classifier::Bayes#effective_vocab_size`
2. `lib/classifier/bayes/packed_layout_math.rb`:
   - `Classifier::Bayes::PackedLayoutMath#positive_row_width`
   - `Classifier::Bayes::PackedLayoutMath#packed_row_width`
   - `Classifier::Bayes::PackedLayoutMath#packed_row_capacity`
   - `Classifier::Bayes::PackedLayoutMath#packed_padding_count`
3. `lib/classifier/lsi/index_math.rb`:
   - `Classifier::LSI::IndexMath#max_svd_rank`
   - `Classifier::LSI::IndexMath#positive_cutoff_count`
   - `Classifier::LSI::IndexMath#bounded_cutoff_index`
   - `Classifier::LSI::IndexMath#effective_vote_window`
   - `Classifier::LSI::IndexMath#bounded_vote_limit`
   - `Classifier::LSI::IndexMath#truncated_rank`
4. `lib/classifier/knn/neighbor_math.rb`:
   - `Classifier::KNN::NeighborMath#neighbor_result_limit`
   - `Classifier::KNN::NeighborMath#release_in_flight_count`
5. `lib/classifier/parallel_batch/partition_math.rb`:
   - `Classifier::ParallelBatch::PartitionMath#positive_worker_count`
   - `Classifier::ParallelBatch::PartitionMath#clamped_default_workers`
   - `Classifier::ParallelBatch::PartitionMath#bounded_worker_count`
   - `Classifier::ParallelBatch::PartitionMath#slice_end_index`
6. `lib/classifier/tfidf/term_math.rb`:
   - `Classifier::TFIDF::TermMath#ngram_window_count`

Every single helper is called on a live production path (verified by caller
spy tests in `test/property/adversarial_contracts_test.rb`,
`test/bayes/trustmark_document_count_test.rb`, and
`test/parallel_batch/trustmark_parity_test.rb`, with `max_svd_rank` spied on
the native sparse LSI path when the C extension is compiled), and every single
proof has a negative mutation control in
`test/verification/test_document_count_proofs.rb` or
`test/verification/test_proof_inventory.rb` demonstrating that an intentionally
broken implementation produces a Z3 `:counterexample`.

These proofs hold under Trustmark's unbounded Ruby Integer model and lexical
source assumptions. They do not prove floating-point arithmetic, matrix
algebra, collections, native C/Rust code, concurrency, or arbitrary Ruby
callers.

## Reproducible commands

```sh
# Full unit + Ractor test suite with CLASSIFIER_TRUSTMARK=1 (default in test_helper.rb)
bundle exec rake test

# Full suite forced onto the pure Ruby backend
NATIVE_VECTOR=true bundle exec rake test

# Exact 22-proof Z3 inventory + mutation counterexamples (requires trusted `z3` on PATH)
bundle exec rake test:proofs

# Ordinary consumer-mode suites with the contract DSL completely inert
bundle exec rake test:consumer_bayes
bundle exec rake test:consumer

# Increase Rantly property cases or pick a custom seed
CONTRACT_PROPERTY_CASES=200 CONTRACT_PROPERTY_SEED=20261229 \
  bundle exec ruby -Ilib -Itest test/property/adversarial_contracts_test.rb
```

CI runs the full test suite on Ruby 3.3, 3.4, 4.0, and 4.1, native C extension
tests on macOS, native stemmer tests on Ruby 3.3/4.0/4.1, Rails 7.2 and 8.1
generator tests, RuboCop, RBS/Steep typechecking on Ruby 3.4, `test:consumer`
on Ruby 4.1 (covering all classifiers, including Bayes), and `test:proofs` with
Z3 on Ruby 4.0 and 4.1.

## Oracle guard

Pull requests also run the `oracle-guard` check. The check fails when a
protected path is added, modified, or deleted:

- runtime contracts in `lib/classifier/contracts.rb` and `lib/classifier/contracts/`
- property tests in `test/property/`
- verification tests in `test/verification/`
- every Rakefile name Rake loads: `rakefile`, `Rakefile`, `rakefile.rb`,
  `Rakefile.rb`, `rakelib`, and every file under `rakelib/`
- `benchmarks/resource_budget.rb`
- `docs/adr/0001-contract-first-verification.md`
- `.github/workflows/ruby.yml`, `.github/workflows/resource-budgets.yml`,
  `.github/workflows/oracle-guard.yml`, and any other workflow that runs
  proofs, consumer checks, or resource budgets
- the guard itself: `script/oracle_guard.rb`, `script/oracle_guard/`, and
  `test/oracle_guard/`

The `pull_request` steps compare each path's git mode and contents. The
`pull_request_target` step reads the pull request file list from the GitHub
API and fails when a protected path appears as `filename` or
`previous_filename`. That API list has no file contents, so the API step
treats every file under `.github/workflows/` as protected. Neither path
decides whether an edit weakens a contract or a test. Runtime checks and
property tests are not proofs. Unrelated files can change without the
override.

A Dependabot pull request that changes any workflow file needs the
maintainer's `oracle-override`. That is an exception to the rule that
Dependabot pull requests need green checks only. Agents must never post
that override.

An OWNER or MEMBER can accept a protected change with a pull request review
in state `APPROVED` or `COMMENTED`. The review counts only when its commit
id is the current head and its body contains a line that is exactly
`oracle-override`. A later push needs a new review. An OWNER or MEMBER
`CHANGES_REQUESTED` review on the same head, submitted after the override
review, revokes it. If the GitHub API call fails, the check fails.

After posting or removing an override, the maintainer re-runs the pull
request's `oracle-guard` job. That job rereads the reviews at that time.
A re-run keeps the head SHA from the original event. If a later push
moved the pull request head, re-run the newest `oracle-guard` run.

The check cannot tell a maintainer from an agent using the maintainer's
credentials. Agents must never post the override. They ask the maintainer
instead, and the maintainer alone posts it.

When the base commit has no `script/oracle_guard.rb`, the `pull_request`
steps print a notice and exit 0, because there is no guard on the base to
enforce. After that script is on the base, later pull requests are checked
by the base commit's guard.

This is a transition. `.github/workflows/oracle-guard.yml` has one job
named `oracle-guard`. GitHub loads that workflow from the pull request
head for `pull_request`, and from master for `pull_request_target`. The
`pull_request_target` steps never check out, fetch, build, or run pull
request head code. They check out the base SHA and read changed files only
through `GET /repos/{repo}/pulls/{n}/files`, and they recheck the pull request
before and after that list. A pull request that edits the
workflow cannot change the `pull_request_target` guard that judges it.

Until the follow-up change removes the `pull_request` trigger, both
triggers emit check runs named `oracle-guard` on the same head. An edited
`pull_request` workflow can therefore shadow the `pull_request_target`
result. Full enforcement depends on the follow-up pull request, which
should land promptly after this transition change.

GitHub documents that `pull_request_target` is an eligible event for
required status checks. Observed `pull_request_target` check runs attach
to the pull request head SHA.

The compare commits endpoint cannot replace the pull request file list.
GitHub documents that compare returns at most 300 changed files, and that
pagination walks commits rather than files. The checker therefore keeps
`GET /repos/{repo}/pulls/{n}/files`, which GitHub caps at 3000 files.

A pull request with 3000 or more changed files fails `oracle-guard`.
GitHub stops the file list at 3000, so a complete list of exactly 3000
files cannot be told apart from a truncated list. The check fails closed
before it reads reviews, so an override cannot pass that case. Split the
pull request until each part changes fewer than 3000 files.

That file list reflects the pull request as it stands during the read, not
a commit pinned snapshot. The checker reads the pull request before and
after pagination and fails closed if the head SHA, base ref, base SHA, or
`changed_files` count changes, or if a filename repeats. A remaining race
is a force push from commit A to commit B and back to A while the file
list is read. The head SHA can match on both reads while some pages came
from B. That residual risk stays until GitHub offers a commit pinned file
list that covers the 3000 file cap.

## Measured consumer cost and isolated packaging check

A repeated paired benchmark (9 alternating repetitions per mode on Ruby 4.1.0
`+YJIT +PRISM [arm64-darwin25]`, both native C extensions compiled, identical
deterministic corpus of 5,000 train/untrain documents and 2,000 warmed scoring
queries) compared exact `master` (`8ffcdc0`) against this branch in consumer
mode (`CLASSIFIER_TRUSTMARK` unset) and checked mode (`CLASSIFIER_TRUSTMARK=1`):

| Metric (median of 9 paired runs) | `master` (`8ffcdc0`) | Consumer mode | Delta vs `master` | Checked mode (`CLASSIFIER_TRUSTMARK=1`) |
| --- | ---: | ---: | ---: | ---: |
| Startup `require 'classifier'` | 15.12 ms / 9,032 allocs | 16.15 ms / 9,845 allocs | +1.03 ms / +813 allocs | 66.01 ms / 17,430 allocs |
| Startup RSS | 34,880 KB | 35,056 KB | +176 KB (+0.5%) | 37,328 KB |
| Train + untrain (5,000 docs) | 103.42 ms / 360,026 allocs | 103.14 ms / 360,027 allocs | -0.28 ms / +1 alloc | 229.57 ms / 1,559,922 allocs |
| Warmed Bayes classify (2,000 docs) | 20.79 ms / 98,240 allocs | 21.07 ms / 98,240 allocs | +0.28 ms / 0 allocs | 35.83 ms / 222,648 allocs |
| Warmed LR classify (2,000 docs) | 29.66 ms / 148,928 allocs | 29.12 ms / 148,928 allocs | -0.54 ms / 0 allocs | 43.58 ms / 260,928 allocs |
| Final RSS | 39,904 KB | 40,176 KB | +272 KB (+0.7%) | 43,616 KB |

These figures are measurements on one synthetic workload and machine, not a
throughput guarantee for other corpora. They confirm zero extra allocations on
warmed Bayes and LogisticRegression scoring (and +1 object across 10,000 Bayes
train+untrain operations) in consumer mode, with the small load-time delta
coming only from loading the five small pure-Ruby integer helper modules while
keeping all runtime contract checker files unloaded. KNN, LSI, and TF-IDF were
not microbenchmarked in this table.

The built `.gem` was also installed in a fresh isolated `GEM_HOME` on Ruby
4.1.0 with `z3` removed from `PATH` and without `trustmark`,
`trustmark-runtime`, or any development gems installed. Only the original
runtime dependencies (`matrix`, `mutex_m`, `rake`) were installed, both native
extensions (`classifier_ext`, `stemmer_ext`) compiled and loaded, all five
classifiers and both CLI tools (`classifier`, `keywords`) ran cleanly, and no
Trustmark or Prism constants or wrappers were present.
