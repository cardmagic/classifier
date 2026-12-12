# Persistence

Every classifier saves and loads the same way. `Classifier::Bayes`,
`Classifier::LogisticRegression`, `Classifier::LSI`, `Classifier::KNN`, and
`Classifier::TFIDF` all share this API.

## Files

```ruby
require "classifier"

classifier = Classifier::Bayes.new(:spam, :ham)
classifier.train(spam: "cheap pills", ham: "meeting tomorrow")

classifier.save_to_file("model.json")

loaded = Classifier::Bayes.load_from_file("model.json")
loaded.classify("pills")
# => "Spam"
```

The format is JSON, so a saved model is readable and portable between Ruby
versions.

## Storage backends

A backend separates the model from where it lives. Assign one, then call `save`
and `load` with no path:

```ruby
classifier.storage = Classifier::Storage::File.new(path: "model.json")
classifier.save

loaded = Classifier::Bayes.load(storage: classifier.storage)
```

The gem ships two backends:

| Backend | Use it for |
|:--|:--|
| `Classifier::Storage::File` | A model on disk |
| `Classifier::Storage::Memory` | Tests, and a model that lives for one process |

```ruby
storage = Classifier::Storage::Memory.new

classifier = Classifier::Bayes.new(:a, :b)
classifier.train(a: "alpha", b: "beta")
classifier.storage = storage
classifier.save

Classifier::Bayes.load(storage: storage).categories
# => ["A", "B"]
```

## Write your own backend

Subclass `Classifier::Storage::Base` and implement four methods.
The storage key (or path) is chosen in `initialize`. The four
methods do not take a key:

```ruby
Classifier::Storage::Base.instance_methods(false).sort
# => [:delete, :exists?, :read, :write]
```

| Method | Contract |
|:--|:--|
| `write(data)` | Store the serialized model |
| `read` | Return what `write` stored, or nil |
| `exists?` | Report whether a model is stored |
| `delete` | Remove the stored model |

A Redis backend looks like this:

```ruby
class RedisStorage < Classifier::Storage::Base
  def initialize(redis:, key:)
    @redis, @key = redis, key
  end

  def write(data) = @redis.set(@key, data)
  def read = @redis.get(@key)
  def delete = @redis.del(@key)
  def exists? = @redis.exists?(@key)
end
```

The same shape covers S3, a SQL table, or any other store.

## Rails

`rails generate classifier:install` adds database storage to a Rails app. Use
it when more than one process or server needs the same trained model. The
generated code needs Rails 7.2 or later. Add `gem "classifier"` to the
Gemfile, then run:

```bash
bundle install
bin/rails generate classifier:install
bin/rails db:migrate
```

The generator creates three files:

| File | Contents |
|:--|:--|
| `db/migrate/<timestamp>_create_trained_classifiers.rb` | The `trained_classifiers` table, with a unique `key` and a `data` text column |
| `app/models/trained_classifier.rb` | The `TrainedClassifier` model |
| `app/models/classifier_storage.rb` | `ClassifierStorage`, a `Classifier::Storage::Base` subclass that stores one model per key |

These files belong to your app, so you can change them. A second run of the
generator does not add a second migration.

Use `ClassifierStorage` to save and load a model:

```ruby
classifier = Classifier::Bayes.new("Spam", "Ham")
classifier.train(spam: "Buy cheap pills now", ham: "Lunch meeting at noon")
classifier.storage = ClassifierStorage.new(key: "spam")
classifier.save

classifier = Classifier::Bayes.load(storage: ClassifierStorage.new(key: "spam"))
classifier.classify("cheap pills")
# => "Spam"
```

`load` raises `Classifier::StorageError` when no model has that key. If code
can run before the first save, start a new model when no model exists:

```ruby
classifier = ClassifierStorage.new(key: "spam").exists? ?
  Classifier::Bayes.load(storage: ClassifierStorage.new(key: "spam")) :
  Classifier::Bayes.new("Spam", "Ham")
```

Train the new model and set its `storage` before you call `save`. A Bayes
model with no training data raises `Classifier::NotFittedError` from
`classify`.

Know these limits:

- The generator is tested on SQLite only, with Rails 7.2 and 8.1.
- One row holds the whole model as JSON, and each `save` writes the whole
  model again. On MySQL the `data` column is a `mediumtext`, which holds up to
  16 MB.
- The last write wins, and there is no locking. If two processes save the same
  key, the second save replaces the first.
- Each process keeps its own copy of the model in memory. To get a save from
  another process, call `reload`. If the copy has unsaved changes, call
  `reload!` to discard them.
- `save_checkpoint` and `load_checkpoint` work only with
  `Classifier::Storage::File`. With `ClassifierStorage`, they raise
  `ArgumentError`.

## Track unsaved changes

`dirty?` reports whether the model changed since the last save:

```ruby
classifier.dirty?
```

`reload` reads the stored model again. If the model has unsaved changes,
it raises `Classifier::UnsavedChangesError` and leaves those changes in
place. `reload!` discards unsaved changes and rereads storage. Both raise
`Classifier::StorageError` when no stored model exists.

## Marshal

Every classifier also supports `Marshal`:

```ruby
data = Marshal.dump(classifier)
restored = Marshal.load(data)
```

Prefer JSON. Only load a marshalled model from a source you trust.

## Checkpoints

Streaming training writes checkpoints, so a long run resumes after a failure:

```ruby
Classifier::Bayes.load_checkpoint(storage: storage, checkpoint_id: "run-1")
```

See [Streaming](streaming.md).
