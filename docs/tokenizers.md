# Tokenizers

A tokenizer turns text into the terms a classifier counts. Every classifier
uses the built-in pipeline unless you pass `tokenizer:`. That pipeline
downcases, strips punctuation, drops stop words and short words, and stems
(see [Configuration](configuration.md#tokenization)). Pass your own tokenizer
to classify on word n-grams, on domain terms, or on languages that do not put
spaces between words, such as Japanese and Chinese.

```ruby
tokenizer = Classifier::Tokenizer::NGram.new(range: [1, 2])

Classifier::Bayes.new(:spam, :ham, tokenizer: tokenizer)
Classifier::LogisticRegression.new(:spam, :ham, tokenizer: tokenizer)
Classifier::LSI.new(tokenizer: tokenizer)
Classifier::KNN.new(k: 3, tokenizer: tokenizer)
Classifier::TFIDF.new(tokenizer: tokenizer)
```

The model uses the tokenizer everywhere it reads text: training, `untrain`,
streaming and batch training, and every query. Leave `tokenizer:` out and
nothing changes; the classifier runs the same code as before.

## The interface

A tokenizer is an object that includes `Classifier::Tokenizer` and defines
`tokenize`:

```ruby
class PipeTokenizer
  include Classifier::Tokenizer

  def tokenize(text)
    text.downcase.split("|")
  end
end

PipeTokenizer.new.tokenize("Ruby|Rails|ruby")
# => ["ruby", "rails", "ruby"]
```

`tokenize` returns the terms in order, repeats included, as strings. The
classifier does the counting and drops empty strings.

A lambda is not accepted, because it cannot be saved. Passing any object
without a `tokenize` method raises `ArgumentError`.

A custom tokenizer replaces the whole pipeline. Lowercasing, stop words,
stemming, and short-word removal become its job, and the classifier's
`min_word_length` is ignored. The model still saves `min_word_length`.

## Built-in tokenizers

`Classifier::Tokenizer::Default` is the built-in pipeline as an object, so you
can start from it and change one setting:

| Option | Default | Effect |
|:--|:--|:--|
| `min_word_length` | `Classifier.config.min_word_length` at construction | Drop words shorter than this |
| `stopwords` | `true` | Drop the stop words in `CORPUS_SKIP_WORDS`. `false` keeps them |
| `symbols` | `false` | Also keep runs of punctuation as terms, as `String#word_hash` does |
| `stemmer` | `:porter` | `:porter2` stems with Porter2, the Snowball English stemmer, instead of Porter |

`Classifier::Tokenizer::NGram` joins adjacent terms of a base tokenizer with
`_`, the joiner TF-IDF's `ngram_range` uses. `range: [1, 2]` gives the single
words followed by the pairs. The base defaults to `Default.new`.

Both are frozen once built, so one instance can be shared between models and
threads.

## Porter2 stemming

Porter2 (the [Snowball English stemmer](https://snowballstem.org/algorithms/english/stemmer.html))
is a later revision of Porter's algorithm. It keeps more words whole, such as
"generously", which Porter cuts to "gener":

```ruby
Classifier::Tokenizer::Default.new.tokenize("generously fairly")
# => ["gener", "fairli"]
Classifier::Tokenizer::Default.new(stemmer: :porter2).tokenize("generously fairly")
# => ["generous", "fair"]

classifier = Classifier::Bayes.new(:spam, :ham, tokenizer: Classifier::Tokenizer::Default.new(stemmer: :porter2))
```

The two stemmers give different terms, so a model keeps the stemmer it was
trained with. To switch a trained model to Porter2, train a new model with the
Porter2 tokenizer on the same data. A saved model stores the stemmer with its
tokenizer and uses it again when loaded.

`Classifier::Stemmer.porter(word)` and `Classifier::Stemmer.porter2(word)`
stem one word. `String#stem` is Porter.

## N-grams

The default pipeline treats "not good" as "good": "not" is a stop word. Keep
stop words and add word pairs, and "not_good" becomes a term of its own:

```ruby
keep_stop_words = Classifier::Tokenizer::Default.new(stopwords: false)
tokenizer = Classifier::Tokenizer::NGram.new(range: [1, 2], base: keep_stop_words)

tokenizer.tokenize("Not good")
# => ["not", "good", "not_good"]

classifier = Classifier::Bayes.new(:positive, :negative, tokenizer: tokenizer)
classifier.train(positive: ["A good movie", "Really good acting", "Good fun for everyone"])
classifier.train(negative: ["Not good at all", "The plot was not good", "Boring and not fun"])

classifier.classify("not good")
# => "Negative"
classifier.classify("good")
# => "Positive"
```

The same training with no tokenizer, or with `NGram` over the default base,
classifies "not good" as "Positive".

Keeping stop words is also what makes "New York" one term. The default base
drops "new" as a stop word:

```ruby
Classifier::Tokenizer::NGram.new(range: [1, 2]).tokenize("The New York Times")
# => ["york", "time", "york_time"]

tokenizer.tokenize("The New York Times")
# => ["the", "new", "york", "time", "the_new", "new_york", "york_time"]
```

N-grams make the vocabulary larger, which costs memory and time, most of all
for LSI, whose term-by-document matrix grows with it. The
[benchmark](../benchmarks/README.md) results compare `NGram` `[1, 2]` with the
default on two public datasets.

TF-IDF has its own `ngram_range`. Use one or the other: `tokenizer:` with an
`ngram_range` other than `[1, 1]` raises `ArgumentError`.

## Japanese and Chinese

The default pipeline splits on spaces, so a Japanese or Chinese sentence
becomes one term and every sentence looks different. Wrap a segmenter gem in
a tokenizer. This example uses
[`tiny_segmenter`](https://rubygems.org/gems/tiny_segmenter) for Japanese.
For Chinese, [`cppjieba_rb`](https://rubygems.org/gems/cppjieba_rb) works the
same way. Neither is a dependency of `classifier`; add the one you need to
your own Gemfile.

```ruby
require "tiny_segmenter"

class JapaneseTokenizer
  include Classifier::Tokenizer

  def tokenize(text)
    TinySegmenter.new.segment(text).grep(/[[:alnum:]]/)
  end
end

JapaneseTokenizer.new.tokenize("野球の試合で、タイガースが勝った。")
# => ["野球", "の", "試合", "で", "タイガース", "が", "勝っ", "た"]

classifier = Classifier::Bayes.new(:sports, :politics, tokenizer: JapaneseTokenizer.new)
classifier.train(sports: ["野球の試合でタイガースが勝った", "サッカーの決勝戦は明日です"])
classifier.train(politics: ["首相が記者会見を開いた", "国会で予算案が可決された"])

classifier.classify("明日は野球の決勝戦")
# => "Sports"
classifier.classify("首相が国会で答弁した")
# => "Politics"
```

`grep(/[[:alnum:]]/)` drops the punctuation and whitespace segments.

With no gem at all, overlapping pairs of characters are a rough substitute:

```ruby
class CharacterPairTokenizer
  include Classifier::Tokenizer

  def tokenize(text)
    text.scan(/[[:alnum:]]+/).flat_map do |run|
      run.ascii_only? || run.length < 2 ? [run.downcase] : run.chars.each_cons(2).map(&:join)
    end
  end
end

CharacterPairTokenizer.new.tokenize("東京は日本の首都")
# => ["東京", "京は", "は日", "日本", "本の", "の首", "首都"]
```

These examples show that the terms reach the classifier. They make no claim
about accuracy on real Japanese or Chinese text; the benchmarks have no such
dataset.

## Save and load

A model saves its tokenizer's class name and `config`, and rebuilds the
tokenizer from them when it loads. JSON files, `save`, `save_to_file`, and
checkpoints all follow these rules:

- The saved JSON has a `"tokenizer"` key only when the model has a tokenizer.
  Models without one save exactly as before.
- `config` returns the settings needed to rebuild the tokenizer: a hash of
  `nil`, `true`, `false`, numbers, strings, and arrays and hashes of those. It
  defaults to `{}`. To rebuild, the class method `from_config` calls
  `new(**config)` with symbol keys; override it when `new` takes something
  else.

```ruby
class SplitTokenizer
  include Classifier::Tokenizer

  def initialize(separator: " ")
    @separator = separator
  end

  def tokenize(text)
    text.downcase.split(@separator)
  end

  def config
    { "separator" => @separator }
  end
end
```

- Saving raises `Classifier::TokenizerError` when the tokenizer does not
  include `Classifier::Tokenizer`, its class has no name, or its `config` is
  not JSON-safe. Nothing is written, an existing file is left as it was, and
  the model stays `dirty?`.
- Loading looks the class up by name. Require the file that defines it before
  you load the model, or loading raises `Classifier::TokenizerError` naming
  the class. A class that does not include `Classifier::Tokenizer` also
  raises, so a model file cannot create an arbitrary Ruby object.
- There is no fallback to the default tokenizer. The saved counts, weights,
  or index were built from your tokenizer's terms, and scoring them with
  other terms would give wrong answers with no error.
- Models saved without a tokenizer, including every model saved by 2.7.2,
  load with the default pipeline as before.

`Marshal.dump` stores the tokenizer object itself. A tokenizer that holds
something Marshal cannot dump, such as a lambda or an IO, raises Ruby's
`TypeError`. JSON is the supported way to save a custom tokenizer.

## Threads

Bayes and logistic regression tokenize outside their internal lock, so
threads that train or query one shared model can call its tokenizer at the
same time. A tokenizer
given to a shared model must be thread-safe. The simplest way is to keep no
state that changes after `initialize`, as the built-in tokenizers do, or to
build any helper objects inside `tokenize`, as `JapaneseTokenizer` does
above.
