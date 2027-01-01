# Product

Classifier is a Ruby gem for classical text classification. It trains models on
examples you provide and classifies new text locally, with no Python, no
external API, and no model service to run. The gem installs the library and two
command line tools, `classifier` and `keywords`.

The [README](../README.md) gives the short tour. This page explains who the gem
is for, what its entry points are, and where each feature is documented in
detail.

## Who uses it

- **Ruby applications** that need a spam filter, a document tagger, or
  support-ticket and intent routing, trained on examples the application holds.
- **Shell users** who classify text with the `classifier` command, with or
  without pretrained models, and extract term weights with `keywords`.

Use it when you need:

- a spam filter, document tagger, or ticket and intent router in Ruby, trained
  on examples you provide;
- similarity search, related-document lookup, or semantic clustering with LSI;
- term weights and keyword extraction with TF-IDF, from Ruby or from the
  `keywords` command;
- streaming training on data larger than memory;
- the `classifier` and `keywords` command line tools.

Do not use it when the job needs a hosted LLM or model API, or when your
project is not Ruby. The gem trains classical models locally and has no
transformer or hosted-API integration. The commands run from a shell via
Homebrew, but the library itself is Ruby-only.

## Entry points

| Entry point | What it provides |
|:--|:--|
| Ruby gem | `require "classifier"` loads the classifiers, TF-IDF, persistence, streaming, tokenizers, evaluation, and configuration. Requires Ruby 3.3 or newer. |
| `classifier` command | Train, classify, search, and manage models from the shell, including the models in a registry. See [classifier](cli.md). |
| `keywords` command | Fit a TF-IDF vocabulary and score the terms of a text. See [keywords](keywords.md). |
| Pretrained models | `classifier -r MODEL` pulls a model from the registry so classification works with no training. `classifier models` lists the models in a registry. See [Pre-trained models](cli.md#pre-trained-models). |

Install the gem with `gem install classifier`, add `gem "classifier"` to a
Gemfile, or install the command line tools with `brew install classifier`. The
source is at [cardmagic/classifier](https://github.com/cardmagic/classifier).

## Classifiers and vectorization

The gem provides four classifiers and a TF-IDF vectorizer. Start with Bayes: it
trains in one pass, needs no fit step, and handles most text classification
tasks.

| Component | Use it for | Reference |
|:--|:--|:--|
| Bayesian | Fast probabilistic classification. The default choice. | [Bayes](bayes.md) |
| Logistic Regression | Linear classification with calibrated probabilities. Train first, then fit before the first classify. | [Logistic Regression](logistic-regression.md) |
| LSI | Semantic similarity, search, related documents, and summaries. | [LSI](lsi.md) |
| k-Nearest Neighbors | Classification with the nearest examples and their votes. | [k-Nearest Neighbors](knn.md) |
| TF-IDF | Term weights, n-grams, document frequency filters. | [TF-IDF](tfidf.md) |

## Shared behavior

- **Persistence**: save and load JSON model files, use the built-in file and
  memory storage backends, or implement a custom backend. The Rails generator
  adds database-backed storage to a Rails 7.2 or later app. See
  [Persistence](persistence.md).
- **Streaming**: train on a stream, an array, or several files one at a time,
  with progress and checkpoints, so peak memory stays flat on a corpus larger
  than memory. See [Streaming](streaming.md).
- **Tokenizers**: use the default pipeline, word n-grams, a tokenizer for
  Japanese or Chinese text, or your own tokenizer object. Porter is the default
  stemmer and Porter2 is opt-in. See [Tokenizers](tokenizers.md).
- **Batch classification**: `classify_batch` returns the labels `classify`
  returns, in input order, with opt-in Ractor parallelism on Bayes and
  logistic regression. See [Batch classification](batch-classification.md).
- **Cross-validation**: `Classifier::Evaluation.cross_validate` reports
  stratified k-fold accuracy, macro-F1, and per-label F1 for any classifier.
  See [Cross-validation](evaluation.md).
- **Configuration**: global settings such as `min_word_length`, and the native
  or pure Ruby linear algebra backend. See [Configuration](configuration.md).

## Requirements and license

Ruby 3.3 or newer. The gem is licensed under LGPL 2.1; see
[LICENSE](../LICENSE).
