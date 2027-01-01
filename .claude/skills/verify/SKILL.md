---
name: verify
description: End-to-end pre-PR verification: docs checks, native build, full test suite, lint, and a real gem install with CLI smoke checks. Use before opening or updating a pull request, then paste the evidence block into the PR description.
---

# Verify before a pull request

A pull request ships evidence, not prose. Run every check below from the
repository root, in order, and stop at the first failure: a red check
blocks the pull request.

Install the bundle first if it is missing:

```bash
bundle install
```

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

`bundle exec rake test` does not compile the C extensions. Compile them
first, then confirm both native backends loaded:

```bash
bundle exec rake compile
bundle exec ruby -Ilib -e 'require "classifier"; abort "C extensions not loaded" unless [Classifier::LSI.backend, Classifier::Stemmer.backend] == %i[native native]'
bundle exec rake test
bundle exec rubocop
```

`rake compile` builds `classifier_ext` and `stemmer_ext`. The backend check
must print nothing and exit 0. `rake test` runs the full suite. `rubocop`
must report no offenses.

## 3. Real install and CLI checks

The test suite runs against the working tree; it never installs the gem.
Build it and install it into a throwaway `GEM_HOME`, then run the CLI
smoke checks in the same shell. Separate shells drop the temporary
`GEM_HOME`, `GEM_PATH`, and `PATH`, so later commands can miss the gem
built from this checkout.

Assign `GEM_HOME` on its own line before any later expansion. A single
`export GEM_HOME=... GEM_PATH=$GEM_HOME` line expands `$GEM_HOME` before
the assignment takes effect.

Save the original `PATH`, `GEM_HOME`, and `GEM_PATH` first, including
whether each gem variable was set. Install a cleanup trap immediately
after that, so a failed check still restores the shell and removes the
temporary directories. Restore the saved gem variables rather than
unsetting them, so an active gemset survives.

Run this whole block as one shell invocation:

```bash
(
set -e
set -o pipefail
REPO_ROOT=$(pwd)
ORIG_PATH="$PATH"
if [ "${GEM_HOME+x}" = x ]; then
  ORIG_GEM_HOME_SET=1
  ORIG_GEM_HOME="$GEM_HOME"
else
  ORIG_GEM_HOME_SET=
  ORIG_GEM_HOME=
fi
if [ "${GEM_PATH+x}" = x ]; then
  ORIG_GEM_PATH_SET=1
  ORIG_GEM_PATH="$GEM_PATH"
else
  ORIG_GEM_PATH_SET=
  ORIG_GEM_PATH=
fi
VERIFY_GEM_HOME=
WORKDIR=

cleanup() {
  status=$?
  set +e
  cd "$REPO_ROOT" || true
  rm -f "$REPO_ROOT"/classifier-*.gem
  if [ -n "$VERIFY_GEM_HOME" ]; then
    rm -rf "$VERIFY_GEM_HOME"
  fi
  if [ -n "$WORKDIR" ]; then
    rm -rf "$WORKDIR"
  fi
  if [ -n "$ORIG_GEM_HOME_SET" ]; then
    export GEM_HOME="$ORIG_GEM_HOME"
  else
    unset GEM_HOME
  fi
  if [ -n "$ORIG_GEM_PATH_SET" ]; then
    export GEM_PATH="$ORIG_GEM_PATH"
  else
    unset GEM_PATH
  fi
  export PATH="$ORIG_PATH"
  hash -r
  trap - EXIT
  exit "$status"
}
trap cleanup EXIT

rm -f classifier-*.gem
gem build classifier.gemspec
VERIFY_GEM_HOME=$(mktemp -d)
GEM_HOME="$VERIFY_GEM_HOME"
export GEM_HOME
export GEM_PATH="$GEM_HOME"
export PATH="$GEM_HOME/bin:$PATH"
hash -r
gem install classifier-*.gem --no-document

classifier --help
classifier --version
keywords --help
keywords --version

WORKDIR=$(mktemp -d)
cd "$WORKDIR"
echo "buy cheap pills" | classifier train spam
echo "meeting notes" | classifier train ham
classifier "you won cheap pills"
printf "ruby is elegant\n" > corpus.txt
keywords fit corpus.txt
keywords "elegant ruby"
)
```

The install compiles the native extensions, so it also proves the gemspec
ships a working `ext/`. `--help` must exit 0 and print usage.
`--version` must exit 0 and print `Classifier::VERSION`.
`classifier "you won cheap pills"` must print the trained category
(`spam`), and `keywords "elegant ruby"` must print `term:score` pairs.

The trap returns to the repository root, deletes the built `.gem` and the
throwaway directories, and restores `PATH`, `GEM_HOME`, and `GEM_PATH` to
the values saved at the start of the block.

## Reporting

Paste a concise evidence block into the pull request description: every
command you ran and its result, with pass counts and exit status. For
example:

```text
bundle exec ruby -Ilib -Itest test/docs/documentation_test.rb: N runs, N assertions, 0 failures, 0 errors (exit 0)
ruby .claude/skills/audit-docs/check_docs.rb: PASS (exit 0)
bundle exec rake compile: classifier_ext and stemmer_ext built (exit 0)
bundle exec rake test: N runs, N assertions, 0 failures, 0 errors (exit 0)
bundle exec rubocop: no offenses detected (exit 0)
gem install classifier-X.Y.Z.gem: installed, extensions compiled (exit 0)
classifier --version: X.Y.Z (exit 0)
```

Never paste output you did not run. A check you skipped is a check that
failed.
