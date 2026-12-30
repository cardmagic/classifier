# LSI

`Classifier::LSI` implements Latent Semantic Indexing. It finds documents that
share meaning, not only shared words, so it answers similarity, search, and
related-document questions that a word-count classifier cannot.

It uses Singular Value Decomposition. A [native C extension](configuration.md)
makes that 5 to 50 times faster, and pure Ruby runs when the extension is
absent.

Long native computations can be interrupted with `Timeout.timeout`: the SVD,
eigen decomposition, and `sparse_gram` loops check for pending interrupts, so
`Timeout::Error` is raised instead of the call running to completion.
`Classifier::Linalg::Matrix.sparse_gram` rejects term indexes above `2**24 - 1`
(16,777,215) with `ArgumentError`.

## Classify

```ruby
require "classifier"

lsi = Classifier::LSI.new
lsi.add(dog: "dog puppy canine bark fetch", cat: "cat kitten feline meow purr")

lsi.classify("My puppy barks")
# => "dog"
```

## Confidence

```ruby
lsi.classify_with_confidence("My puppy barks")
# => ["dog", 1.0]
```

The second value runs from 0.0 to 1.0.

## Voting

`classify`, `vote`, and `classify_with_confidence` pick a category from the
indexed items most similar to the text. By default each of the nearest
`vote_neighbors` items (`Classifier::LSI::DEFAULT_VOTE_NEIGHBORS`) adds its
cosine similarity to its categories, so a category with many loosely related
items does not win on size alone. The `cutoff` argument (default `0.30`) still
caps the neighbors at that fraction of the index.

```ruby
lsi = Classifier::LSI.new(vote_neighbors: 10)
lsi.vote_neighbors
# => 10
```

`vote: :sum` restores the rule of classifier 2.7.2 and earlier, which sums the
raw similarity of every item in the top `cutoff` fraction of the index:

```ruby
lsi = Classifier::LSI.new(vote: :sum)
lsi.vote_rule
# => :sum
```

Both settings are saved with the index by `to_json` and `save`.

### No matching terms

When every vote is 0, `classify` still returns a category. This happens when
the text has no terms the index knows, holds only skip words, or is an empty
string. The category is one of the zero-vote categories, chosen by the order of
the indexed items and the vote rule, so it says nothing about the text.
`classify_with_confidence` returns `[nil, nil]` for the same text:

```ruby
lsi = Classifier::LSI.new
lsi.add(dog: "dog puppy canine bark fetch", cat: "cat kitten feline meow purr")

lsi.classify("quantum chromodynamics")
# => "dog"

lsi.classify_with_confidence("quantum chromodynamics")
# => [nil, nil]

lsi.vote("quantum chromodynamics")
# => {"dog"=>0.0}
```

To detect "no match", call `classify_with_confidence` and check for `nil`.
An index with a single item is the exception: that item always receives the
whole vote, so `classify_with_confidence` returns `[category, 1.0]` for any
text.

`classify` returns `nil` when no vote can be cast: none of the neighbors that
vote has a category (items added with `<<` have none), the index is empty, or
the index is not built yet.

## Search

```ruby
lsi.search("puppy", 2)
# => ["dog puppy canine bark fetch", "cat kitten feline meow purr"]
```

The second argument caps the result count. Results come back in descending
order of similarity.

## Related documents

```ruby
lsi.find_related("dog puppy canine bark fetch", 1)
# => ["cat kitten feline meow purr"]
```

## Add documents

`add` takes categories as keywords:

```ruby
lsi.add(dog: "dog puppy canine bark fetch")
lsi.add(tech: ["Ruby is elegant", "Python is popular"])
```

`add` converts each keyword category to a String. `add_item` takes the item
first, then its categories, and accepts a block that converts the item to
text:

```ruby
lsi.add_item("dog puppy canine", :dog)
lsi.add_item(article, :tech) { |a| a.body }
```

`add_item` stores each category exactly as you pass it, so a Symbol category
stays a Symbol. `classify` and `classify_with_confidence` return the category
in the stored form:

```ruby
lsi = Classifier::LSI.new
lsi.add(dog: "dog puppy canine bark fetch")
lsi.classify("My puppy barks")
# => "dog"

lsi = Classifier::LSI.new
lsi.add_item("dog puppy canine bark fetch", :dog)
lsi.classify("My puppy barks")
# => :dog
```

## The index

LSI builds an index before it answers a query. By default it rebuilds whenever
it needs to. Turn that off to add many documents and rebuild once:

```ruby
lsi = Classifier::LSI.new(auto_rebuild: false)
lsi.add(dog: "dog puppy canine bark fetch")
lsi.add(cat: "cat kitten feline meow purr")
lsi.build_index
```

```ruby
lsi.needs_rebuild?
# => false
```

## Incremental mode

Incremental mode adds documents through Brand's algorithm, with no full
rebuild.

Turn `auto_rebuild` off. Incremental mode needs the whole starting corpus in
place before the first index build:

```ruby
lsi = Classifier::LSI.new(incremental: true, auto_rebuild: false, max_rank: 100)
lsi.add(tech: [
  "Ruby is an elegant programming language for web development",
  "Python is a popular programming language for data science",
  "JavaScript runs in browsers and powers modern web applications",
  "Java is a compiled language used for enterprise backend systems",
  "Rust provides memory safety without a garbage collector runtime"
])
lsi.build_index

lsi.incremental_enabled?
# => true

lsi.add(tech: "Go is a fast compiled language for backend systems")
lsi.incremental_enabled?
# => true
```

`build_index` stores the U matrix that later updates need. It stores that
matrix only while incremental mode is on.

**Leave `auto_rebuild` at its default and incremental mode never starts.** Each
`add` rebuilds at once, so the index builds from the first two documents, and
the next `add` measures its vocabulary growth against that tiny start. The
growth trips the threshold below, incremental mode switches off, and a later
`build_index` cannot turn it back on.

### The fallback

An added document that grows the vocabulary by more than 20 percent of its
size at the first build is too large a shift for an incremental update. LSI
then turns incremental mode off and rebuilds in full. The results stay correct.
The speed advantage stops.

The fallback is permanent. Call `enable_incremental_mode!` to resume:

```ruby
lsi.enable_incremental_mode!(max_rank: 100)
lsi.build_index(force: true)
```

An `add` for a document that is already in the index also rebuilds in full,
because the old text is part of the stored matrix. Incremental mode stays on.
Use `add_batch` to replace many documents: it rebuilds once, at the end.

`current_rank` reports the count of positive singular values.
`disable_incremental_mode!` turns the mode off by hand.

A corpus of a few documents grows its vocabulary quickly, so incremental mode
suits a large starting corpus and small later additions.

## Inspect the model

```ruby
lsi.items          # every indexed document
lsi.categories_for("dog puppy canine bark fetch")
lsi.remove_item("dog puppy canine bark fetch")
```

`singular_values` returns the raw values after `build_index`, and
`singular_value_spectrum` returns the variance each dimension explains.

`highest_ranked_stems` names the stems that carry a document:

```ruby
lsi.highest_ranked_stems("dog puppy canine bark fetch loyal", 3)
# => [:dog, :puppi, :canin]
```

The document must already be indexed, or the call raises.

`highest_relative_content` returns the documents nearest the center of the
whole set, which describes what a corpus is mostly about:

```ruby
lsi.highest_relative_content(2)
```

It returns an empty array while the index still needs a rebuild.

## Add without categories

`<<` indexes a document with no category, for search and similarity only:

```ruby
lsi << "bird sparrow robin fly nest feather"
```

## Add in batches

`add_batch` adds everything, then builds once if `auto_rebuild` is on. An
incremental index also builds once with `auto_rebuild` off, if the batch replaced
a document or caused [the fallback](#the-fallback). `add_batch` reports progress like the streaming API:

```ruby
lsi.add_batch(
  tech: ["Ruby is elegant", "Python is popular"],
  sports: ["soccer goal", "basketball hoop"]
) { |progress| puts progress.completed }
```

See [Streaming](streaming.md).

## Summaries

The gem adds `summary` to `String`:

```ruby
text = "The dog barks loudly. The cat sleeps quietly. " \
       "Birds sing sweetly in the morning light."

text.summary(1)
# => "The cat sleeps quietly."
```

The argument sets how many sentences come back.

## Constructor options

| Option | Default | Meaning |
|:--|:--|:--|
| `auto_rebuild` | `true` | Rebuild the index automatically after a change |
| `incremental` | `false` | Use Brand's algorithm to add documents |
| `max_rank` | 100 | Rank cap in incremental mode |
| `min_word_length` | 3 | Drop words shorter than this |
| `tokenizer` | `nil` | Your own tokenizer, used for indexing and queries; it ignores `min_word_length`. See [Tokenizers](tokenizers.md) |

## Save and load

```ruby
lsi.save_to_file("model.json")
loaded = Classifier::LSI.load_from_file("model.json")
```

See [Persistence](persistence.md).
