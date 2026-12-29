# Verified Bayes count transitions

Classifier uses [Trustmark](https://github.com/cardmagic/trustmark) 0.1 for
development-only runtime contracts and source verification. Normal
`gem install classifier` does **not** install Trustmark, load its verifier, or
wrap methods in runtime checks. Contract declarations are inert on library
load unless explicitly opted in. Z3 is only needed for verification, never
for ordinary library use.

The test suite enables checks before loading Classifier. To opt in during
local development (with development dependencies installed), set
`CLASSIFIER_TRUSTMARK=1` before requiring Classifier. The choice is made
at load time. An application that separately uses Trustmark does not
implicitly enable Classifier's checks. `bundle exec rake test:consumer_bayes`
exercises the ordinary Bayes paths with checks off, and CI runs that task on
Ruby 4.1. Production behavior remains ordinary
Ruby arithmetic; contract violations are detected during development and CI,
not raised by default for consumers.

Three private helpers in `lib/classifier/bayes.rb` implement real count transitions
under the same lock as the existing single-document, batch and untraining paths.
The increment contract proves exactly one document is added, and the decrement
contract proves positive counts decrease exactly once, zero and negative
integer counts remain unchanged, and valid nonnegative counts cannot become
negative. The excess-word-removal helper proves that the amount removed is exactly the
minimum of the trained and requested occurrence counts, and for valid
nonnegative inputs it is nonnegative and bounded by both. The real untraining
caller applies it when the request exceeds the stored word count, then uses the
same removed amount for category and global totals. With development checks enabled, before any mutation or cache
invalidation, untraining checks all excess removals using the fresh token hash
as a local plan. Document-count contracts are also checked before marking the
model dirty. A contract rejection leaves the affected operation's model and
cache state unchanged. In consumer mode the contract-only preflight is skipped. The common branch already
has requested ≤ stored and avoids the per-token contract wrapper. Legacy
negative Integer removal semantics stay unchanged; with development mode
enabled, malformed noninteger inputs are rejected at the contracted
document-count and excess-removal boundaries.

These are mathematical proofs of the helper expressions under the supported
Ruby Integer model. They do not claim proof of all of Bayes, tokenization,
locks, caches, floating-point probability scores, native code or data restoration.

## Runtime checks and property tests

With `CLASSIFIER_TRUSTMARK=1`, additional runtime contracts in
`lib/classifier/contracts.rb` check whole-model count invariants after Bayes
training, batch training, untraining and category removal, and before Bayes
classification scores are returned. They require nonnegative Integer document
and word counts, each category word total to equal the sum of its stored word
counts, and the global word total to equal the sum of category totals. Models
whose counts were already inconsistent before an operation skip the new
whole-model count check for that operation, and classification skips the score
check for those models. Bayes score checks require one log
probability per category, no NaN or positive infinity, finite nonpositive
scores for categories with at least one document, and exactly -Infinity for
categories with zero documents. Logistic regression checks require
probabilities that are finite, in [0, 1] and sum to 1 within 1e-9, and finite
raw logits with one entry per category. The checker lives outside
`lib/classifier/bayes.rb` so the three proved helper contracts remain the
exact proof inventory of that file.

`test/property/count_and_score_contracts_test.rb` uses Rantly with at least 50
generated cases per property and a fixed default seed. `CONTRACT_PROPERTY_CASES`
may raise the case count and `CONTRACT_PROPERTY_SEED` may change the seed.
Failures print the seed, case number, and traced input. The properties cover
random training, batch training and untraining sequences against an independent
count model, forced empty, repeated, Unicode and over-untraining cases, single
document and reverse-order untraining reversibility, first and repeated Bayes
classification including an empty category and packed inference parity, and
fitted logistic regression probability and logit models. Direct checker tests
show violations raise Trustmark postcondition errors for negative counts,
inconsistent totals, NaN, and positive or infinite Bayes scores.

These runtime checks and property tests are not formal proofs. The three
document-count helper proofs above are the only properties verified with Z3.

Run the same release-gating verification locally with a trusted `z3` executable:

```sh
bundle install
bundle exec rake test:proofs
```

The task requires exactly the three named proof obligations, reads production
source directly, and proves that mutations (the actual historical unconditional
decrement, increment-by-zero, and unbounded excess-word removal) produce
counterexamples. Unit tests
exercise the actual training and untraining callers as well as the runtime
boundary. CI runs proof verification in the Ruby 4.0 and 4.1 test jobs; the other normal
unit jobs do not require a solver; proof tests are explicitly excluded from
the ordinary test task. Ruby 4.1 also joins the existing native
stemmer and Rails generator matrices. The lockfile uses Bundler 4.1.4,
which avoids the Ruby 4.1 Pathname incompatibility in Bundler 4.0.3, and JSON
3.3.2, matching the Ruby 4.1 default gem. The 4.1
unit/native jobs enable rb-sys's supported compiled-header fallback when
building PackedArena 0.3.0 from source, so native inference tests remain enabled.

A local Ruby 4.1 benchmark used the same native stemmer for exact master and
this candidate, training then untraining 5,000 short documents over seven
repetitions. Median elapsed time was 0.155s baseline, 0.152s consumer mode and
0.161s with development checks enabled. No consumer-mode regression was
measured on this synthetic workload; these figures are not a throughput
promise for other corpora. Scoring does not call the verified helpers.

The candidate gem was also built and installed with native extensions on
Ruby 4.1 in a temporary gem home with no Trustmark installed. Ordinary training
and untraining succeeded with the original runtime dependency list and without
method wrappers or the verifier.
