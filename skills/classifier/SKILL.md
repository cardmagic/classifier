# Text Classification with Classifier

Use when: User asks to classify text, detect spam, analyze sentiment, detect emotions, or use pre-trained ML models.

## Pre-trained Models

Run `classifier models` to see all available models. Common ones:

| Model | Command | Use Case |
|-------|---------|----------|
| `sms-spam-filter` | `classifier -r sms-spam-filter "text"` | Spam detection |
| `imdb-sentiment` | `classifier -r imdb-sentiment "text"` | Sentiment analysis |
| `emotion-detection` | `classifier -r emotion-detection "text"` | Emotion classification |

## Quick Classification

```bash
# Classify with a pre-trained model
classifier -r <model-name> "text to classify"

# Example: detect spam
classifier -r sms-spam-filter "You won a free iPhone! Click here now!"

# Example: sentiment analysis
classifier -r imdb-sentiment "This movie was absolutely terrible"

# Example: emotion detection
classifier -r emotion-detection "I am so happy today"
```

The first use of `-r` downloads the model into the local cache. Later runs use the cache.

## Custom Training

Training reads examples from stdin or from files, not from a quoted string argument. `train` writes the model to `./classifier.json` by default, or to the path given with `-f`. Later commands use the same file.

```bash
# Train from stdin
echo "Great product, love it" | classifier train positive
echo "Terrible quality, waste of money" | classifier train negative

# Train from files
classifier train positive reviews/good/*.txt
classifier train negative reviews/bad/*.txt

# Classify after training
classifier "This product exceeded my expectations"
```

## Model Management

There is no `save` or `load` subcommand. Persistence is the model file (`-f`, default `./classifier.json`). Registry models are listed with `models`, downloaded with `pull`, and used with `-r` or with `-f` after a pull.

```bash
# List registry models
classifier models

# Download a registry model into the local cache
classifier pull sms-spam-filter

# Or write it to a file, then use that file
classifier pull sms-spam-filter -o my-model.json
classifier -f my-model.json "You won a free iPhone! Click here now!"

# Show JSON details of a local model file that already exists (default ./classifier.json)
classifier info
classifier -f my-model.json info

# Train and classify with an explicit model file
echo "Great product, love it" | classifier -f custom.json train positive
echo "Terrible quality, waste of money" | classifier -f custom.json train negative
classifier -f custom.json "This product exceeded my expectations"
```

`classifier info` reports the local file passed with `-f`. It does not take a registry model name.

## Best Practices

1. For quick classification tasks, use pre-trained models first
2. For custom domains, train with representative examples from each category
3. Use `classifier models` to discover available pre-trained models
4. Balance training data across categories for best results
