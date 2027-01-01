---
name: verify
description: "End-to-end pre-PR verification: docs checks, native build, full test suite, lint, and a real gem install with CLI smoke checks. Use before opening or updating a pull request, then paste the evidence block into the PR description."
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

The static docs checks must pass. The documented examples live in
`test/docs/documentation_test.rb`, which `rake test` already runs as part
of `test:main`. Do not run that file here, before the C extensions are
compiled.

Run this block as one shell invocation:

```bash
(
set -e
ruby .claude/skills/audit-docs/check_docs.rb
)
```

`check_docs.rb` must exit 0. Failures are static docs problems (dashes,
links, anchors); fix the docs. The full docs audit lives in
`.claude/skills/audit-docs/SKILL.md`.

## 2. Build, test, lint

`bundle exec rake test` depends on `test:main` and `test:ractor` only. It
does not compile the C extensions, and it does not run `test:consumer` or
`test:proofs`. `test:main` includes `test/docs/documentation_test.rb`, so
compile first and the documented examples then run against the native
backends.

Run this block as one shell invocation:

```bash
(
set -e
bundle exec rake compile
bundle exec ruby -Ilib -e 'require "classifier"; abort "C extensions not loaded" unless [Classifier::LSI.backend, Classifier::Stemmer.backend] == %i[native native]'
bundle exec rake test
bundle exec rake test:consumer
bundle exec rake test:proofs
NATIVE_VECTOR=true bundle exec rake test
bundle exec rubocop
)
```

`rake compile` builds `classifier_ext` and `stemmer_ext`. The backend check
must print nothing and exit 0. `rake test` runs the unit and Ractor suites,
including the documentation tests. A `documentation_test.rb` failure means
the docs and the code disagree; fix one side, never weaken an assertion.
`rake test:consumer` reruns the ordinary consumer paths with the contract
DSL inert. `rake test:proofs` checks the Z3 proof inventory and needs `z3`
on `PATH`. `NATIVE_VECTOR=true bundle exec rake test` reruns the suite with
the LSI backend forced to pure Ruby. `rubocop` must report no offenses.
When Rails generators change, also run `bundle exec rake test:rails` with
`BUNDLE_GEMFILE` set to a file in `gemfiles/`, as CI does.

## 3. Real install and CLI checks

The test suite runs against the working tree; it never installs the gem.
Build it into a throwaway directory and install it into a throwaway
`GEM_HOME`, then run the CLI smoke checks in the same shell. Separate
shells drop the temporary `GEM_HOME`, `GEM_PATH`, and `PATH`, so later
commands can miss the gem built from this checkout.

Assign `GEM_HOME` on its own line before any later expansion. A single
`export GEM_HOME=... GEM_PATH=$GEM_HOME` line expands `$GEM_HOME` before
the assignment takes effect.

Install a cleanup trap before creating the throwaway directories, so a
failed check still removes them. The block runs in a subshell, so the
parent shell environment is unchanged. `trap 'exit 130' INT` and
`trap 'exit 143' TERM` make an interrupt still run the EXIT cleanup.

`gem install` fetches the gemspec runtime dependencies into the throwaway
`GEM_HOME`. Isolating `GEM_PATH` to that directory still lets Ruby load
its default gems. Call the installed binaries by their full paths so an
older gem already on `PATH` cannot hide a broken gemspec.

Clear `RUBYLIB`, `RUBYOPT`, `BUNDLE_GEMFILE`, `BUNDLE_BIN_PATH`,
`RUBYGEMS_GEMDEPS`, and `NATIVE_VECTOR` before setting `GEM_HOME`, so a
checkout path, Bundler setup, or leftover fallback flag cannot load the
working tree or skip the native backends. Record the repository Ruby
before `cd "$WORKDIR"` with
`RUBY_BIN=$(ruby -rrbconfig -e 'print RbConfig.ruby')`. Put that
interpreter's directory on `PATH` immediately after `"$GEM_HOME/bin"`,
and run the installed-backend check with `"$RUBY_BIN"`, so rbenv, asdf,
or mise cannot switch interpreters outside the repository.

Run this whole block as one shell invocation:

```bash
(
set -e
set -o pipefail
VERIFY_GEM_HOME=
WORKDIR=

cleanup() {
  rc=$?
  set +e
  if [ -n "$VERIFY_GEM_HOME" ]; then
    rm -rf "$VERIFY_GEM_HOME"
  fi
  if [ -n "$WORKDIR" ]; then
    rm -rf "$WORKDIR"
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

unset RUBYLIB RUBYOPT BUNDLE_GEMFILE BUNDLE_BIN_PATH RUBYGEMS_GEMDEPS NATIVE_VECTOR
RUBY_BIN=$(ruby -rrbconfig -e 'print RbConfig.ruby')

VERIFY_GEM_HOME=$(mktemp -d)
gem build classifier.gemspec --output "$VERIFY_GEM_HOME/classifier.gem"
GEM_HOME="$VERIFY_GEM_HOME"
export GEM_HOME
export GEM_PATH="$GEM_HOME"
export PATH="$GEM_HOME/bin:$(dirname "$RUBY_BIN"):$PATH"
gem install "$VERIFY_GEM_HOME/classifier.gem" --no-document --no-user-install
hash -r

test "$(command -v classifier)" = "$GEM_HOME/bin/classifier"
test "$(command -v keywords)" = "$GEM_HOME/bin/keywords"

help_out=$("$GEM_HOME/bin/classifier" --help)
grep -q '^Usage: classifier' <<< "$help_out"
version_out=$("$GEM_HOME/bin/classifier" --version)
expected_version=$("$RUBY_BIN" -Ilib -e 'require "classifier/version"; print Classifier::VERSION')
test "$version_out" = "$expected_version"

keywords_help=$("$GEM_HOME/bin/keywords" --help)
grep -q '^Usage: keywords' <<< "$keywords_help"
keywords_version=$("$GEM_HOME/bin/keywords" --version)
test "$keywords_version" = "$expected_version"

WORKDIR=$(mktemp -d)
cd "$WORKDIR"
"$RUBY_BIN" -e 'require "classifier"; abort "Installed C extensions not loaded" unless [Classifier::LSI.backend, Classifier::Stemmer.backend] == %i[native native]'
echo "buy cheap pills" | "$GEM_HOME/bin/classifier" train spam
echo "meeting notes" | "$GEM_HOME/bin/classifier" train ham
classify_out=$("$GEM_HOME/bin/classifier" "you won cheap pills")
test "$classify_out" = "spam"
printf "ruby is elegant\n" > corpus.txt
"$GEM_HOME/bin/keywords" fit corpus.txt
keywords_out=$("$GEM_HOME/bin/keywords" "elegant ruby")
grep -Eq '(^| )[^ :]+:[0-9]' <<< "$keywords_out"
)
```

The install compiles the native extensions. From `$WORKDIR`, without
`-Ilib`, `"$RUBY_BIN"` must load the installed gem with both native
backends:
`[Classifier::LSI.backend, Classifier::Stemmer.backend] == %i[native native]`.
`--help` must exit 0 and print usage that starts with `Usage: classifier`
or `Usage: keywords`. `--version` must exit 0 and print
`Classifier::VERSION`. `classifier "you won cheap pills"` must print
`spam`, and `keywords "elegant ruby"` must print `term:score` pairs.

The trap deletes the throwaway directories.

## Reporting

Paste a concise evidence block into the pull request description: every
command you ran and its result, with pass counts and exit status. For
example:

```text
ruby .claude/skills/audit-docs/check_docs.rb: PASS (exit 0)
bundle exec rake compile: classifier_ext and stemmer_ext built (exit 0)
bundle exec ruby -Ilib -e '... native backends ...': backends native (exit 0)
bundle exec rake test: N runs, N assertions, 0 failures, 0 errors (exit 0), including documentation_test.rb
bundle exec rake test:consumer: N runs, N assertions, 0 failures, 0 errors (exit 0)
bundle exec rake test:proofs: proof inventory passed (exit 0)
NATIVE_VECTOR=true bundle exec rake test: N runs, N assertions, 0 failures, 0 errors (exit 0)
bundle exec rubocop: no offenses detected (exit 0)
gem install "$VERIFY_GEM_HOME/classifier.gem" --no-document --no-user-install: installed, extensions compiled (exit 0)
"$RUBY_BIN" -e 'require "classifier"; abort "Installed C extensions not loaded" unless [Classifier::LSI.backend, Classifier::Stemmer.backend] == %i[native native]': backends native (exit 0)
"$GEM_HOME/bin/classifier" --help: Usage: classifier (exit 0)
"$GEM_HOME/bin/classifier" --version: X.Y.Z (exit 0)
"$GEM_HOME/bin/keywords" --help: Usage: keywords (exit 0)
"$GEM_HOME/bin/keywords" --version: X.Y.Z (exit 0)
classifier train and classify: spam (exit 0)
keywords fit and score: term:score pairs (exit 0)
```

Never paste output you did not run. A check you skipped is a check that
failed.
