---
name: verify
description: End-to-end pre-PR verification: docs checks, native build, full test suite, lint, and a real gem install with CLI smoke checks. Use before opening or updating a pull request, then paste the evidence block into the PR description.
---

# Verify before a pull request

A pull request ships evidence, not prose. Run every check below from the
repository root, in order, and stop at the first failure: a red check
blocks the pull request.

## 1. Docs checks

The documented examples must run, and the static docs checks must pass:

```bash
bundle exec ruby -Ilib -Itest test/docs/documentation_test.rb
ruby .claude/skills/audit-docs/check_docs.rb
```

Both must exit 0. A `documentation_test.rb` failure means the docs and the
code disagree; fix one side, never weaken an assertion. `check_docs.rb`
failures are static docs problems (dashes, links, anchors); fix the docs.
The full docs audit lives in `.claude/skills/audit-docs/SKILL.md`.

## 2. Build, test, lint

```bash
bundle exec rake compile
bundle exec rake test
bundle exec rubocop
```

`rake compile` builds the native C extensions, `rake test` runs the full
suite, and `rubocop` must report no offenses.

## 3. Real install and CLI checks

The test suite runs against the working tree; it never installs the gem.
Build it and install it into a throwaway `GEM_HOME`, exactly as a new
user would:

```bash
rm -f classifier-*.gem  # drop stale builds so the glob matches one gem
gem build classifier.gemspec
export GEM_HOME=$(mktemp -d)
export GEM_PATH="$GEM_HOME"
export PATH="$GEM_HOME/bin:$PATH"
gem install classifier-*.gem --no-document
```

The install compiles the native extensions, so it also proves the gemspec
ships a working `ext/`. Then run both executables:

```bash
classifier --help
classifier --version
keywords --help
keywords --version
```

Each must exit 0 and print usage or the version.

## 4. End-to-end CLI check

In a throwaway directory, train a small model and score text with both
executables:

```bash
cd $(mktemp -d)
echo "buy cheap pills" | classifier train spam
echo "meeting notes" | classifier train ham
classifier "you won cheap pills"
printf "ruby is elegant\n" > corpus.txt
keywords fit corpus.txt
keywords "elegant ruby"
```

`classifier` must print the trained category (`spam`), and `keywords` must
print `term:score` pairs.

When finished, clean up: delete the built `.gem` and the throwaway `GEM_HOME`
and temp directories, return to the repository root, then `unset
GEM_HOME GEM_PATH` and remove the prepended `bin` entry from `PATH` so
later commands run against the normal gem environment.

## Reporting

Paste a concise evidence block into the pull request description: every
command you ran and its result, with pass counts and exit status. For
example:

```text
bundle exec rake test: all test files passed (exit 0)
bundle exec rubocop: no offenses detected (exit 0)
ruby .claude/skills/audit-docs/check_docs.rb: PASS (exit 0)
gem install classifier-3.3.0.gem: installed, extensions compiled (exit 0)
classifier --version: 3.3.0 (exit 0)
```

Never paste output you did not run. A check you skipped is a check that
failed.