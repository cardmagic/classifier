# Naive Bayes comparison - 2026-12-28

Measured by `benchmarks/compare_naive_bayes.rb`: three Naive Bayes implementations on the
SMS Spam corpus. Numbers come from one run on the machine in Environment; they are not a
benchmark suite.

## Environment

| Field | Value |
| --- | --- |
| Date | 2026-12-28T11:09:05Z |
| Ruby | ruby 4.0.10 (2026-11-19 revision a704b7cd95) +PRISM [arm64-darwin27] |
| classifier | 3.3.0 (this checkout) |
| classifier-reborn | 2.3.0 |
| LSI backend | ruby |
| OS | Darwin 27.2.0 arm64 |
| CPU | 24 CPUs |
| Split | stratified 80/20, seed 42 |

## Dataset

SMS Spam (`sms_spam`) from https://archive.ics.uci.edu/static/public/228/sms+spam+collection.zip, archive SHA-256
`1587ea43e58e82b14ff1f5425c88e17f8496bfcdb67a583dbff9eefaf9963ce3`. 4460 training and 1114
held-out test messages.

## Results

| Implementation | Accuracy | Spam P | Spam R | Spam F1 | Train (s) | Predict (ms/msg) | LOC |
| --- | --- | --- | --- | --- | --- | --- | --- |
| classifier (checkout) | 0.9811 | 0.9267 | 0.9329 | 0.9298 | 0.101 | 0.021 | 442 |
| classifier-reborn | 0.9758 | 0.8861 | 0.9396 | 0.9121 | 0.132 | 0.032 | 175 |
| hand-rolled NB | 0.9803 | 0.915 | 0.9396 | 0.9272 | 0.035 | 0.009 | 43 |

## Implementations

### classifier (checkout)

- Version: 3.3.0
- Source: this checkout (lib/)
- Tokenization: Classifier::Bayes default (word_hash: stemmed word frequencies, stopwords filtered)
- Smoothing: Classifier::Bayes library default
- LOC: 442 (lib/classifier/bayes.rb)

### classifier-reborn

- Version: 2.3.0
- Source: rubygems (pinned gem)
- Tokenization: ClassifierReborn::Bayes default (word tokenizer, fast-stemmer stemming)
- Smoothing: ClassifierReborn::Bayes library default
- LOC: 175 (lib/classifier-reborn/bayes.rb)

### hand-rolled NB

- Version: not counted
- Source: benchmarks/lib/handrolled_nb.rb (this repository)
- Tokenization: downcase + scan(/[a-z]+/); no stemming, no stop-word removal
- Smoothing: Laplace add-one: P(w|c) = (count(w,c) + 1) / (total_words(c) + vocabulary_size)
- LOC: 43 (benchmarks/lib/handrolled_nb.rb)

## Confusion matrices

### classifier (checkout)

| gold \ predicted | ham | spam | (none) |
| --- | --- | --- | --- |
| ham | 954 | 11 | 0 |
| spam | 10 | 139 | 0 |

### classifier-reborn

| gold \ predicted | ham | spam | (none) |
| --- | --- | --- | --- |
| ham | 947 | 18 | 0 |
| spam | 9 | 140 | 0 |

### hand-rolled NB

| gold \ predicted | ham | spam | (none) |
| --- | --- | --- | --- |
| ham | 952 | 13 | 0 |
| spam | 9 | 140 | 0 |

## How to read this

- LOC counts non-blank, non-comment lines of each primary Bayes source file; gem counts are partial.
- Implementations tokenize differently, so accuracy is not a pure algorithm comparison.
- Timings are wall-clock and vary; accuracy, spam P/R/F1, and LOC are deterministic.
- The hand-rolled NB uses Laplace add-one smoothing; the gems use library defaults.
