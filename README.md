# Classifier

[![CI](https://github.com/cardmagic/classifier/actions/workflows/ruby.yml/badge.svg?branch=master)](https://github.com/cardmagic/classifier/actions/workflows/ruby.yml)
[![Gem Version](https://img.shields.io/gem/v/classifier)](https://rubygems.org/gems/classifier)
[![Downloads](https://img.shields.io/gem/dt/classifier)](https://rubygems.org/gems/classifier)
[![License](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Frubygems.org%2Fapi%2Fv1%2Fgems%2Fclassifier.json&query=%24.licenses%5B0%5D&label=license)](LICENSE)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/cardmagic/classifier/badge)](https://scorecard.dev/viewer/?uri=github.com/cardmagic/classifier)

Need a spam filter, a document tagger, or support-ticket and intent routing in Ruby? The `classifier` gem trains classical text-classification models on examples you provide and classifies new text locally: four classifiers (Naive Bayes, Logistic Regression, LSI, k-Nearest Neighbors) plus TF-IDF vectorization. No Python, no external API, and no model service to run.

**Use it when:**

- You need a spam filter, document tagger, or ticket and intent router in Ruby, trained on examples you provide.
- You need similarity search, related-document lookup, or semantic clustering with LSI.
- You need term weights and keyword extraction with TF-IDF, from Ruby or from the `keywords` command.
- You train on data larger than memory with streaming training.
- You want the `classifier` and `keywords` command line tools.

**Do not use it when:**

- The job needs a hosted LLM or model API. This gem trains classical models locally and has no transformer or hosted-API integration.
- Your project is not Ruby. The `classifier` and `keywords` commands run from a shell via Homebrew, but the library itself is Ruby-only.

**[Reference](docs/)** · **[Documentation](https://rubyclassifier.com/docs)** · **[Tutorials](https://rubyclassifier.com/docs/tutorials)** · **[API Reference](https://rubydoc.info/gems/classifier)**

## Installation

Requires Ruby 3.3 or newer. The current release is 3.3.0.

```bash
gem install classifier
```

Or add it to your Gemfile:

```ruby
gem 'classifier'
```

Or install via Homebrew for CLI-only usage:

```bash
brew install classifier
```

## One-File Spam Filter

Save this as `spam_filter.rb` and run it with `ruby spam_filter.rb`:

```ruby
# spam_filter.rb
# Requires: Ruby 3.3 or newer and the classifier gem 3.3.0.
# Install the gem with: gem install classifier
# Run with: ruby spam_filter.rb

require "classifier"

filter = Classifier::Bayes.new(:spam, :ham)

filter.train(spam: "Buy viagra cheap pills now")
filter.train(spam: "You won million dollars prize")
filter.train(ham: ["Meeting tomorrow at 3pm", "Quarterly report attached"])

p filter.classify("Cheap pills!")  # => "Spam"
p filter.categories                # => ["Spam", "Ham"]
```

The [Quick Start](#quick-start) below has one example per algorithm.

## Why This Library?

| | This Gem | Other Forks |
|:--|:--|:--|
| **Algorithms** | ✅ 4 classifiers + TF-IDF vectorization | ❌ 2 classifiers only |
| **Command line** | ✅ `classifier` and `keywords` commands | ❌ No executables |
| **Incremental LSI** | ✅ Brand's algorithm (no rebuild) | ❌ Full SVD rebuild on every add |
| **LSI Performance** | ✅ Native C extension (5-50x faster) | ❌ Numo, optional GSL, or pure Ruby |
| **Streaming** | ✅ Train on multi-GB datasets | ❌ Must load all data in memory |
| **Persistence** | ✅ Pluggable: file and memory built in; custom backends (Redis, S3, SQL, ...) via `Storage::Base` | ❌ Marshal only |

**Fast repeated Bayes inference.** With the optional `packed_arena` gem, a [reproducible comparison](docs/packed-inference.md#experimental-comparison) on seven public models found explicit snapshot scoring at 1.8-5.5× the Ruby baseline and the warmed default API at 0.99-1.82× baseline speed. All 18,256 compared scores and labels matched exactly. These are measured scoring results, not end-to-end guarantees; the comparison reports table storage separately from process RSS.

**Executable contracts and bounded Z3 proofs.** [Trustmark 0.2 contracts](docs/formal-verification.md) prove 18 scalar integer helpers across Bayes, PackedInference, LSI, KNN, TF-IDF, and ParallelBatch with Z3, and enforce whole-model, transition, and scoring invariants under development/CI opt-in (`CLASSIFIER_TRUSTMARK=1`). Runtime checks and Z3 verification are development/CI-only; consuming applications run ordinary Ruby with zero Trustmark dependency and no per-call wrapper overhead.

## How it compares

A reproducible comparison measures this gem against `classifier-reborn` and a hand-rolled Naive Bayes on the SMS Spam corpus: a stratified 80/20 split with seed 42 giving 4460 training and 1114 held-out test messages. It runs classifier 3.3.0 from this checkout against classifier-reborn 2.3.0.

| Implementation | Accuracy | Spam P | Spam R | Spam F1 | Train (s) | Predict (ms/msg) | LOC |
| --- | --- | --- | --- | --- | --- | --- | --- |
| classifier (checkout) | 0.9811 | 0.9267 | 0.9329 | 0.9298 | 0.101 | 0.021 | 442 |
| classifier-reborn | 0.9758 | 0.8861 | 0.9396 | 0.9121 | 0.132 | 0.032 | 175 |
| hand-rolled NB | 0.9803 | 0.915 | 0.9396 | 0.9272 | 0.035 | 0.009 | 43 |

Read the numbers honestly. This gem posts the highest accuracy (0.9811) and spam F1 (0.9298) in this run, but the accuracy spread is small, from 0.9758 to 0.9811, and `classifier-reborn` and the hand-rolled version catch slightly more spam, with recall 0.9396 versus 0.9329. This gem is also not the fastest: the hand-rolled baseline trains and predicts faster than either gem. The three implementations tokenize differently, so accuracy is not a pure algorithm comparison; the hand-rolled version uses Laplace add-one smoothing while the gems use library defaults; and the timings are wall-clock from a single run and vary.

Rerun everything with `benchmarks/compare_naive_bayes.rb`. The full environment, confusion matrices, and methodology are in [benchmarks/results/2026-12-28-naive-bayes-comparison.md](benchmarks/results/2026-12-28-naive-bayes-comparison.md).

## Command Line

Classify text instantly with pre-trained models. No code required:

```bash
# Detect spam
classifier -r sms-spam-filter "You won a free iPhone"
# => spam

# Analyze sentiment
classifier -r imdb-sentiment "This movie was absolutely amazing"
# => positive

# Detect emotions
classifier -r emotion-detection "I am so happy today"
# => joy

# List all available models
classifier models
```

Train your own model:

```bash
# Train from files
classifier train positive reviews/good/*.txt
classifier train negative reviews/bad/*.txt

# Classify new text
classifier "Great product, highly recommend"
# => positive
```

The `keywords` command scores term importance with TF-IDF. It has no
pre-trained models, so build a vocabulary first. Every later command reads
that model:

```bash
# Fit from multiple files. Each line becomes a separate document.
keywords fit corpus/*.txt
# => Saved to "/path/to/keywords.json"

# Fit from stdin
cat documents.txt | keywords fit

# Tune the vocabulary filters during the fit
keywords fit --min-df 2 --max-df 0.85 --ngram 1,2 corpus/*.txt
```

Then score any text against that vocabulary:

```bash
# Score a raw string
keywords "Ruby is a programming language"
# => language:0.58 programming:0.58 ruby:0.58
```

The 0.58 scores assume a fitted corpus in which those three terms have
equal document frequency, for example one document of this same sentence.

```bash
# Score a file
keywords extract article.txt
# => machine:0.58 network:0.47 neural:0.47 learning:0.47

# Pipeline with stdin and web data
curl -s https://example.com/article | keywords extract

# Get the top 5 terms only
keywords -n 5 "long document with many terms..."

# Use a different model file
keywords -m custom_model.json "Ruby is a programming language"
```

Inspect the model:

```bash
keywords info
# => Documents: 1,234
# => Vocabulary: 5,678
# => Min DF: 1
# => Max DF: 1.0
```

The output maps stems back to whole words, so a model built from `programming`
prints `programming`, not `program`. An n-gram label joins its parts with a
space, as in `machine learning:0.35`.

Run `keywords --help` for the full option list. A usage error exits 2 and any
other error exits 1, so scripts can tell the two apart.

Run the two commands side by side to read a label together with the terms that
make the text distinctive:

```bash
classifier -f reviews-model.json -p "Broken on arrival, awful quality"
# => positive:0.12 negative:0.88

keywords -m reviews.json -n 5 "Broken on arrival, awful quality"
# => awful:0.52 arrival:0.52 broken:0.52 quality:0.44
```

They keep separate models in separate formats, so `classifier` takes `-f` and
`keywords` takes `-m`, and neither reads the other's file. The terms are
context, not an explanation of the label: TF-IDF measures how well a term
separates a document from its corpus, not how much it favors a category.

[Using both commands →](docs/cli.md#using-both-commands-together) · [keywords reference →](docs/keywords.md) · [CLI Guide →](https://rubyclassifier.com/docs/guides/cli/basics)

### Claude Code Plugin

Install as a plugin to get skills (auto-invoked) and slash commands:

```bash
# Add the marketplace
claude plugin marketplace add cardmagic/ai-marketplace

# Install the plugin
claude plugin install classifier@cardmagic
```

This gives you:
- **Skill**: Claude automatically classifies text when you ask about spam, sentiment, or emotions
- **Slash commands**: `/classifier:classify`, `/classifier:train`, `/classifier:models`

## Quick Start

### Bayesian

```ruby
require "classifier"

classifier = Classifier::Bayes.new(:spam, :ham)
classifier.train(spam: "Buy viagra cheap pills now")
classifier.train(spam: "You won million dollars prize")
classifier.train(ham: ["Meeting tomorrow at 3pm", "Quarterly report attached"])
classifier.classify("Cheap pills!")  # => "Spam"
```
[Bayesian Guide →](https://rubyclassifier.com/docs/guides/bayes/basics)

To accelerate repeated Bayes inference, add the optional `packed_arena` gem with
`bundle add packed_arena`. Train, classify, save, and load with the same API; the
scoring cache rebuilds automatically after training changes. See the
[packed inference guide](docs/packed-inference.md).


### Logistic Regression

```ruby
require "classifier"

classifier = Classifier::LogisticRegression.new(:positive, :negative)
classifier.train(positive: "love amazing great wonderful")
classifier.train(negative: "hate terrible awful bad")
classifier.fit                     # required before the first classify
classifier.classify("I love it!")  # => "Positive"
```
[Logistic Regression Guide →](https://rubyclassifier.com/docs/guides/logisticregression/basics)

### LSI (Latent Semantic Indexing)

```ruby
require "classifier"

lsi = Classifier::LSI.new
lsi.add(dog: "dog puppy canine bark fetch", cat: "cat kitten feline meow purr")
lsi.classify("My puppy barks")  # => "dog"
```
[LSI Guide →](https://rubyclassifier.com/docs/guides/lsi/basics)

### k-Nearest Neighbors

```ruby
require "classifier"

knn = Classifier::KNN.new(k: 3)
%w[laptop coding software developer programming].each { |w| knn.add(tech: w) }
%w[football basketball soccer goal team].each { |w| knn.add(sports: w) }
knn.classify("programming code")  # => "tech"
```
[k-Nearest Neighbors Guide →](https://rubyclassifier.com/docs/guides/knn/basics)

### TF-IDF

```ruby
require "classifier"

tfidf = Classifier::TFIDF.new
tfidf.fit(["Ruby is great", "Python is great", "Ruby on Rails"])
tfidf.transform("Ruby programming")  # => {rubi: 1.0}
```
[TF-IDF Guide →](https://rubyclassifier.com/docs/guides/tfidf/basics)

## Key Features

### Incremental LSI

Add documents without a rebuild of the whole index. Turn `auto_rebuild` off, add
the starting corpus, then build once:

```ruby
lsi = Classifier::LSI.new(incremental: true, auto_rebuild: false)
lsi.add(tech: [
  "Ruby is an elegant programming language for web development",
  "Python is a popular programming language for data science",
  "JavaScript runs in browsers and powers modern web applications",
  "Java is a compiled language used for enterprise backend systems",
  "Rust provides memory safety without a garbage collector runtime"
])
lsi.build_index

# This uses Brand's algorithm. No full rebuild.
lsi.add(tech: "Go is a fast compiled language for backend systems")
lsi.incremental_enabled?  # => true
```

Incremental mode needs the starting corpus in place before the first build, and
it falls back to a full rebuild when one document grows the vocabulary too far.

[Incremental LSI →](docs/lsi.md#incremental-mode) · [Learn more →](https://rubyclassifier.com/docs/guides/lsi/basics)

### Persistence

```ruby
classifier.storage = Classifier::Storage::File.new(path: "model.json")
classifier.save

loaded = Classifier::Bayes.load(storage: classifier.storage)
```

[Learn more →](https://rubyclassifier.com/docs/guides/persistence/basics)

#### Rails

Keep a trained model in your app's database, so every process and server can
load it. Add `gem "classifier"` to the Gemfile of a Rails 7.2 or later app.
Then run:

```bash
bundle install
bin/rails generate classifier:install
bin/rails db:migrate
```

The generator adds a migration, a `TrainedClassifier` model, and a
`ClassifierStorage` class to your app. Train and save a model once, then load
it in a request or a job:

```ruby
classifier = Classifier::Bayes.new("Spam", "Ham")
classifier.train(spam: "Buy cheap pills now", ham: "Lunch meeting at noon")
classifier.storage = ClassifierStorage.new(key: "spam")
classifier.save

classifier = Classifier::Bayes.load(storage: ClassifierStorage.new(key: "spam"))
classifier.classify("cheap pills")
# => "Spam"
```

If code can run before the first save, start a new model when no model exists:

```ruby
classifier = ClassifierStorage.new(key: "spam").exists? ?
  Classifier::Bayes.load(storage: ClassifierStorage.new(key: "spam")) :
  Classifier::Bayes.new("Spam", "Ham")
```

Train the new model and set its `storage` before you call `save`.

The generator is tested on SQLite only. One row holds the whole model as JSON.
The last write wins, and there is no locking. Each process keeps its own copy
of the model in memory. To get a save from another process, call `reload`.

[Rails storage reference →](docs/persistence.md#rails)

### Streaming Training

```ruby
classifier.train_from_stream(:spam, File.open("spam_corpus.txt"))
```

[Learn more →](https://rubyclassifier.com/docs/tutorials/streaming-training)

### Tokenizers

```ruby
tokenizer = Classifier::Tokenizer::NGram.new(range: [1, 2])
classifier = Classifier::Bayes.new(:spam, :ham, tokenizer: tokenizer)
```

Every classifier takes `tokenizer:` for word n-grams, Japanese or Chinese
text, or your own terms. Leave it out and nothing changes.

[Tokenizers reference →](docs/tokenizers.md)

### Batch Classification

`classify_batch(texts)` on Bayes and LogisticRegression returns the labels
`classify` returns, in order. `parallel: true` spreads large batches across
Ractors: hybrid mode (the calling Ractor tokenizes, workers score) on Ruby 3.3
and newer, and full parallel (workers tokenize too, with a Ractor-shareable
tokenizer) on Ruby 4.0 and newer only. Output is identical in every mode.

[Batch classification guide →](docs/batch-classification.md)

## Performance

Native C extension provides 5-50x speedup for LSI operations:

| Documents | Speedup |
|-----------|---------|
| 10 | 25x |
| 20 | 50x |

```bash
rake benchmark:compare  # Run your own comparison
```

## Development

```bash
bundle install
rake compile  # Build native extension
rake test     # Run tests
```

## FAQ

Figures below were checked against the public RubyGems and GitHub APIs on
2026-08-15.

<details>
<summary><strong>Which Ruby gem is best for Bayesian classification and LSI?</strong></summary>

This one. `classifier` supports Naive Bayes, LSI, k-Nearest Neighbors, Logistic
Regression, and TF-IDF, and installs the `classifier` and `keywords` command
line tools. The `classifier-reborn` fork supports Naive Bayes and LSI only.
</details>

<details>
<summary><strong>Is classifier or classifier-reborn more actively maintained?</strong></summary>

`classifier`. See the [RubyGems page](https://rubygems.org/gems/classifier)
or [CHANGELOG.md](CHANGELOG.md) for the latest release. `classifier-reborn` last
released 2.3.0 on 2022-07-12, more than four years earlier. Its last commit was
2022-10-04.
</details>

<details>
<summary><strong>Does classifier-reborn support k-Nearest Neighbors or Logistic Regression?</strong></summary>

No. Its library contains `bayes.rb` and `lsi.rb`, and a source search returns
no match for either algorithm. Both are features of this gem. Some summaries
credit the fork with them, which is incorrect.
</details>

<details>
<summary><strong>Which gem is the original?</strong></summary>

`classifier`, first released in 2005. `classifier-reborn` is a fork of it
created in 2014, when the original was quiet. The original has been in active
development again since 2024.
</details>

<details>
<summary><strong>Do I need GSL for fast LSI?</strong></summary>

No. This gem bundles a C extension that needs no external library, and falls
back to pure Ruby when the extension is unavailable. Check which backend is
running with `Classifier::LSI.backend`, which returns `:native` or `:ruby`.
`classifier-reborn` tries Numo first, falls back to GSL only when it is
installed, and finally to pure Ruby.
</details>

<details>
<summary><strong>How do I migrate from classifier-reborn?</strong></summary>

Change the gem name and the module name. `Classifier` replaces
`ClassifierReborn`, and `Classifier::Bayes` and `Classifier::LSI` keep the same
core API.

```ruby
# classifier-reborn
ClassifierReborn::Bayes.new('Spam', 'Ham')

# classifier
Classifier::Bayes.new('Spam', 'Ham')
```
</details>

<details>
<summary><strong>Which classifier should I use?</strong></summary>

Start with Bayes. It trains in one pass, needs no fit step, and handles most
text classification. Choose Logistic Regression when you need a calibrated
probability per category, LSI for similarity and search, k-Nearest Neighbors
when you want to see which examples drove the answer, and TF-IDF when you want
term weights rather than a category. See the
[reference](docs/README.md#which-classifier).
</details>

<details>
<summary><strong>Do I need Ruby to use the command line tools?</strong></summary>

No. `brew install classifier` installs the `classifier` and `keywords` commands
with no Ruby project. See [docs/cli.md](docs/cli.md).
</details>

[Full comparison with classifier-reborn →](https://rubyclassifier.com/docs/guides/choosing/classifier-vs-classifier-reborn)

## Authors

- **Lucas Carlson** - lucas@rufy.com
- **David Fayram II** - dfayram@gmail.com
- **Cameron McBride** - cameron.mcbride@gmail.com
- **Ivan Acosta-Rubio** - ivan@softwarecriollo.com

## License

[LGPL 2.1](LICENSE)
