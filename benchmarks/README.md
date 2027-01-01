# Accuracy benchmarks (G4)

This folder measures how accurately the **published** classifier gem sorts
text on two public corpora. It installs the gem from RubyGems through its own
`Gemfile`, so the numbers describe the release users install, not the source
in this repository. It adds nothing to the gem: no runtime dependency, no CI
job, and nothing under `lib/`.

The speed benchmark for LSI's native extension lives in `../benchmark/` and is
unrelated.

`classify_batch.rb` times `classify_batch` (serial, hybrid, and full parallel
Ractor modes) on the same held-out test sets. Unlike `run.rb`, it loads this
repository's `lib/` and runs with the repository's own bundle; see the comment
at the top of the script.

`resource_budget.rb` is a standalone allocation and wall-time check for
`Classifier::Bayes` training and classification; see "Resource budgets" below.

## Run it

Requirements: Ruby 3.3 or newer, Bundler, a C compiler (classifier and
fast-stemmer build native extensions on install), `unzip`, and `tar`.

```bash
cd benchmarks
bundle install
bundle exec ruby run.rb
```

The script downloads both datasets into `benchmarks/data/` (ignored by git),
checks each archive against a pinned SHA-256, trains and scores every
algorithm, and writes `results/YYYY-MM-DD-classifier-3.0.0.json` (every number
at full precision) and a Markdown table with the same name. It refuses to run
if the loaded gem is not 3.0.0 or was loaded from this repository, unless you
pass `--load-checkout` (see "Branch comparisons" below).

Useful options:

| Option | Default | Effect |
| --- | --- | --- |
| `--datasets sms,20ng` | both | Which corpora to run |
| `--algorithms bayes,logistic_regression,lsi` | all three | Which algorithms to run |
| `--seed N` | `42` | Seed for the SMS split, CV folds, LSI sample, and logistic regression's shuffle |
| `--lsi-train-cap N` | `500` | Stratified LSI training sample size; `0` uses the full training set (see below) |
| `--lsi-scaling LIST` | `250,500,1000` | SMS sample sizes on which to time LSI `build_index`; `none` skips it |
| `--load-checkout` | off | Load classifier from this repository's `lib/` instead of the published gem (branch comparisons only) |
| `--tokenizer NAME` | not set | With `--load-checkout` only: `default` (the built-in pipeline) or `ngram:MIN-MAX` (`Classifier::Tokenizer::NGram` over `Classifier::Tokenizer::Default`, passed as `tokenizer:` to every model) |
| `--calibration` | off | Also report ECE, multiclass Brier score, and a 10-bin reliability table for the held-out test set (see "Calibration" below). Probabilities: Bayes, softmax of `Bayes#classifications`; logistic regression, `LogisticRegression#probabilities`; LSI, share of `LSI#vote` (cutoff 0.30). The LSI vote share is not a probability. KNN: not reported |

## Protocol

This follows the G4 benchmark protocol approved for the 2.7.2 baseline. The
3.0.0 rerun uses the same datasets, split, seed, LSI sample size, and scoring.

- **Gem**: classifier 3.0.0 from RubyGems with default settings for every
  algorithm: `Classifier::Bayes`, `Classifier::LogisticRegression` (learning
  rate 0.1, L2 0.01, 100 iterations, tolerance 1e-4), and `Classifier::LSI`
  (`build_index` cutoff 0.75, `classify` cutoff 0.30). The LSI backend in use
  (`native` or `ruby`) is recorded in the results.
- **SMS Spam Collection**: one stratified 80/20 train/test split with seed 42.
  Each label is rounded separately, so the test set has 965 ham and 149 spam
  (1,114 messages) and training has 4,460. The 5-fold stratified
  cross-validation runs on the training portion only. The corpus contains
  repeated messages; they are kept as published, and the results state how
  many distinct texts appear on both sides of the split. The
  `sms-spam-filter` registry model is not used, since it was trained on this
  corpus.
- **20 Newsgroups**: the published "bydate" split (11,314 training and 7,532
  test posts) with no reshuffling. Each post's header block (everything
  before the first blank line) is removed; the body, quoted replies, and
  signatures are kept. Files that are not valid UTF-8 are read as ISO-8859-1.
- **Scoring**: models never see test rows during training, and each reported
  run touches the test set once. SMS reports accuracy, spam precision, recall,
  and F1, and the confusion matrix. 20 Newsgroups reports accuracy and
  macro-F1. A model that returns no category for an item is counted wrong and
  reported as unclassified.
- **Timing**: training time and prediction time per item, measured on one
  machine in one process. They are indicative only.
- **Memory**: on Linux, each training run records the peak resident set size
  (RSS) of the process. Before training, the script writes `5` to
  `/proc/self/clear_refs` to reset the peak, then reads `VmHWM` from
  `/proc/self/status` after training. `peak_rss_bytes` includes memory that
  was already in use, such as the loaded dataset; `start_rss_bytes` shows
  that amount. If the reset fails, `peak_rss_since` is `process_start` and
  the peak can come from an earlier step. On other systems the fields are
  `null` and the Markdown shows `n/a`.

### LSI training size

`Classifier::LSI#build_index` runs a dense singular value decomposition over
every stem and document in the index. Its cost grows much faster than the
number of documents, so LSI is trained on a stratified sample of 500 training
documents (same seed) and scored on the full test set. The results file
records the measured `build_index` time at several sample sizes and the size
a full index would need, so the gap is visible rather than hidden. LSI's
numbers are therefore not directly comparable with Bayes and logistic
regression, which train on the full training set. Pass `--lsi-train-cap 0` to
attempt a full-size index.

### Branch comparisons

`--load-checkout` is the exception to the published-gem check. It loads
`Classifier` from this repository's `lib/` so that a branch can be measured
with the same datasets, splits, seed, and scoring. The script aborts if the
Ruby code or the native extension comes from somewhere else. Compile the
extension in the repository root first, or set `NATIVE_VECTOR=true` to
measure the pure Ruby backend:

```bash
bundle install && bundle exec rake compile
cd benchmarks
bundle install
bundle exec ruby run.rb --load-checkout --lsi-train-cap 0
```

The results files are named `YYYY-MM-DD-classifier-checkout-<commit>`, and
they record `classifier_source: "checkout"`.

`--tokenizer` compares tokenizers on a checkout. It is rejected without
`--load-checkout`, because the published-gem run measures the gem's default
settings only. It changes only the tokenizer each model is built with; the
datasets, splits, seed, metrics, and scoring stay the same. The run records
the tokenizer in the JSON (`environment.tokenizer` and `options.tokenizer`)
and in the Markdown environment table. `--tokenizer default` passes no
`tokenizer:` argument, so it runs the same code as leaving the option out and
keeps the usual file names. Any other tokenizer adds a suffix, for example
`YYYY-MM-DD-classifier-checkout-<commit>-tokenizer-ngram-1-2`. Without
`--tokenizer`, the files and their layout are the same as before.

```bash
bundle exec ruby run.rb --load-checkout --tokenizer ngram:1-2
```

### Calibration

`--calibration` measures how closely the probability of each predicted label
matches how often that label is correct. It is report-only and changes no
other number. The script computes it once, on the held-out test set, from the
same trained model that gives the accuracy numbers. It does not compute it on
the cross-validation folds.

- **Confidence** is the probability of the label that `predict` returns. If
  that label does not have the highest probability, the row counts in
  `top_label_not_argmax`.
- **ECE** uses 10 equal-width bins on [0, 1]; confidence 1.0 goes in the last
  bin.
- **Brier** is the multiclass score over all labels, from 0 to 2. With two
  labels (SMS), it is twice the usual binary Brier score.
- **Probability sources**: Bayes uses the softmax of the
  `Bayes#classifications` log scores (as the CLI `-p` option does). Logistic
  regression uses `LogisticRegression#probabilities`. LSI uses each label's
  share of `LSI#vote` at the default cutoff 0.30. The LSI vote share is not a
  model probability. When the LSI votes sum to zero, the row has no
  probability: it is left out of N, ECE, Brier, and the bins and counted in
  `no_probability`, and accuracy scores it as before. KNN is not in this
  harness, so its calibration is not reported.

The JSON adds a `calibration` object to each test result: `bins`, `n`,
`no_probability`, `top_label_not_argmax`, `ece`, `brier`, and `reliability`
(one entry per bin with `lower`, `upper`, `count`, `mean_confidence`, and
`accuracy`). `calibration` is `null` for a model that gives no probabilities.
The Markdown adds a "Calibration" section to each dataset. The file names end
in `-calibration`, so a calibration run does not overwrite other results:

```bash
bundle exec ruby run.rb --load-checkout --calibration --lsi-train-cap 0 --lsi-scaling none
```

### Reproducibility

Bayes and LSI are deterministic. Logistic regression shuffles its training
data with `Kernel#rand`, which the script seeds before each fit. With the same
Ruby version, gem version, and seed, accuracy, precision, recall, and F1 should
match the committed results exactly. Timings vary from run to run and machine
to machine.

## Comparison with alternatives

`compare_naive_bayes.rb` is a second benchmark script. Where `run.rb` compares
algorithms inside one gem, this script compares Naive Bayes implementations
across gems: `Classifier::Bayes` loaded from this repository's `lib/`,
`ClassifierReborn::Bayes` from the `classifier-reborn` gem pinned in `Gemfile`,
and a small hand-rolled multinomial NB in `lib/handrolled_nb.rb`. It reuses the
G4 helpers for the SMS Spam dataset download, checksum, stratified 80/20 split
with seed 42, and scoring, so its numbers measure the same held-out test set as
the G4 Bayes rows. Where `run.rb` loads the published gem, this script loads
this checkout.

```bash
cd benchmarks
bundle install
bundle exec ruby compare_naive_bayes.rb
```

The script reports accuracy, spam precision, recall, and F1, training time and
prediction time per message, and source lines of code for each implementation,
and writes dated JSON and Markdown results into `results/` next to the G4
results. Accuracy and the scored metrics are deterministic across runs;
wall-clock times vary. The measured numbers and the notes on tokenizers,
smoothing, and LOC counting live in the results files, not in this README.

## Resource budgets

`resource_budget.rb` is a standalone regression check for `Classifier::Bayes`
training and classification cost, not an accuracy benchmark. It builds a
fixed synthetic ham/spam corpus from seed `20_261_229`, measures allocations
(`GC.stat(:total_allocated_objects)`) and wall time (`Process.clock_gettime`)
for training a fresh model and for classifying 200 documents (split between
`classify` and `classifications`), and compares the medians of five
repetitions against separate allocation and time ceilings.

Run it from the repository root after compiling the native stemmer:

```bash
bundle exec rake compile
bundle exec ruby -Ilib benchmarks/resource_budget.rb
```

The default ceilings are calibrated for Ruby 4.0.10 on arm64-darwin27 (Apple
M2 Ultra) with the native stemmer and packed inference. Ruby 3.4 on Linux
uses separate allocation ceilings calibrated from GitHub `ubuntu-latest`
runners; the time ceilings stay the same. The script aborts with a
diagnostic when the stemmer backend is not `native`, and exits 1 listing every
exceeded ceiling. To print the raw measurements as JSON instead, run
`bundle exec ruby -Ilib benchmarks/resource_budget.rb --measure`. That mode
sets `CLASSIFIER_TRUSTMARK=0` itself before Classifier loads, so the caller
does not need to set it; any other value in the environment is overridden.
It aborts with a diagnostic when Classifier was already loaded with contracts
enabled.

## Data sources and licenses

The datasets are downloaded at run time and are not stored in this repository.

| Dataset | Source | SHA-256 of the archive | License |
| --- | --- | --- | --- |
| SMS Spam Collection v.1 | [UCI Machine Learning Repository](https://archive.ics.uci.edu/dataset/228/sms+spam+collection), `https://archive.ics.uci.edu/static/public/228/sms+spam+collection.zip` | `1587ea43e58e82b14ff1f5425c88e17f8496bfcdb67a583dbff9eefaf9963ce3` | UCI lists it under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The bundled readme says Tiago A. Almeida and José María Gómez Hidalgo hold the copyright, provides the corpus as is, and asks users to cite Almeida, Gómez Hidalgo, and Yamakami, "Contributions to the study of SMS spam filtering: new collection and results", ACM DocEng 2011. |
| 20 Newsgroups, bydate version | [Jason Rennie's 20 Newsgroups page](http://qwone.com/~jason/20Newsgroups/), `http://qwone.com/~jason/20Newsgroups/20news-bydate.tar.gz` | `8f1b2514ca22a5ade8fbb9cfa5727df95fa587f4c87b786e15c759fa66d95610` | The source page states no license. The posts are Usenet messages collected by Ken Lang; the set is widely used for research. |

If the official 20 Newsgroups host cannot be reached, the script falls back to
the Internet Archive's copy of the same URL:

`https://web.archive.org/web/2024id_/http://qwone.com/~jason/20Newsgroups/20news-bydate.tar.gz`

The script accepts either download only if its SHA-256 is
`8f1b2514ca22a5ade8fbb9cfa5727df95fa587f4c87b786e15c759fa66d95610`, which is
also the checksum scikit-learn pins for this file. Any archive with a different
checksum is rejected.

## Committed baseline: classifier 2.7.2

`results/2026-11-30-classifier-2.7.2.md` and `.json` come from one full run of
`bundle exec ruby run.rb` with default options at commit `84886c1`, which took
2,369 seconds. Logistic regression's training on 20 Newsgroups accounts for
1,835 seconds of that.

- **Source actually used for 20 Newsgroups in that run: the Internet Archive
  copy, not qwone.com.** The run log shows the request to
  `http://qwone.com/~jason/20Newsgroups/20news-bydate.tar.gz` failing (the
  host was unreachable from the run machine), followed by a download from
  `https://web.archive.org/web/2024id_/http://qwone.com/~jason/20Newsgroups/20news-bydate.tar.gz`.
  That file's SHA-256 matched the pinned
  `8f1b2514ca22a5ade8fbb9cfa5727df95fa587f4c87b786e15c759fa66d95610`.
  The results file's `source` field names the official URL, because that is
  the dataset's origin; it doesn't record which mirror served the bytes. The
  SMS Spam archive came from UCI directly.
- The results file says LSI was trained on "a stratified sample of 500
  training documents" for both datasets. Rounding per label made the actual
  20 Newsgroups sample 499 posts. The test table shows the exact counts.
- A second SMS-only run (`--datasets sms --lsi-scaling none`) produced
  identical accuracy, precision, recall, F1, confusion matrices, and
  cross-validation fold scores for all three algorithms.
- LSI trained on 500 SMS documents and 499 newsgroup posts (the per-label
  rounding of a 500-document sample), so its scores mainly show the cost of
  the training cap, not LSI's accuracy with a full index.

## Committed rerun: classifier 3.0.0

`results/2026-12-09-classifier-3.0.0.md` and `.json` come from one full run
of `bundle exec ruby run.rb` with default options (the published 3.0.0 gem
installed from RubyGems into a clean `GEM_HOME`, Ruby 3.3.14, the
`--load-checkout` flag off), at commit `d0151b4`. It took 83 seconds. The
run used the same datasets, archive checksums, split, seed 42, and LSI sample
size as the 2.7.2 baseline, so the two are directly comparable. Both runs
used the default settings of the gem they measured, and 3.0.0's defaults
differ from 2.7.2's for logistic regression (feature scaling), LSI
(voting), and the native SVD, so a difference in score includes those
changes.

- Test-set accuracy and F1 from a second full run were identical to the
  first, as were the cross-validation scores. Only timings and memory
  readings vary.
- LSI again trained on a 500-document stratified sample (499 posts for 20
  Newsgroups), so its scores still reflect the cap.
- The 2.7.2 baseline's Ruby was a `x86_64-linux-gnu` build and this
  run's was a `x86_64-linux` build of the same 3.3.14 release; each file
  records the build.
