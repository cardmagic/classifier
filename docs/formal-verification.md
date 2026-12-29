# Verified Bayes document counts

Classifier uses [Trustmark](https://github.com/cardmagic/trustmark) 0.1 for
runtime contracts and optional Z3 source verification. Normal `gem install
classifier` installs the runtime dependency; Z3 is only needed for the
verification task, not for training, classification, or ordinary tests.

Two private helpers in `lib/classifier/bayes.rb` implement real count transitions
under the same lock as the existing single-document, batch and untraining paths.
The increment contract proves exactly one document is added, and the decrement
contract proves positive counts decrease exactly once, zero and negative
integer counts remain unchanged, and valid nonnegative counts cannot become
negative. For malformed legacy noninteger document counts, the runtime boundary
now rejects training/untraining instead of silently doing noninteger arithmetic.

These are mathematical proofs of the helper expressions under the supported
Ruby Integer model. They do not claim proof of all of Bayes, tokenization,
locks, caches, floating-point probability scores, native code or data restoration.

Run the same release-gating verification locally with a trusted `z3` executable:

```sh
bundle install
bundle exec rake test:proofs
```

The task requires exactly the two named proof obligations, reads production
source directly, and proves that mutations (the actual historical unconditional
decrement and an increment-by-zero) produce counterexamples. Unit tests
exercise the actual training and untraining callers as well as the runtime
boundary. CI runs proof verification in the Ruby 4.0 and 4.1 test jobs; the other normal
unit jobs do not require a solver. Ruby 4.1 also joins the existing native
stemmer and Rails generator matrices. The lockfile uses Bundler 4.1.4,
which avoids the Ruby 4.1 Pathname incompatibility in Bundler 4.0.3, and JSON
3.3.2, matching the Ruby 4.1 default gem. The 4.1
unit/native jobs enable rb-sys's supported compiled-header fallback when
building PackedArena 0.3.0 from source, so native inference tests remain enabled.

A local Ruby 3.4.7 synthetic benchmark of 5,000 short documents (batch training
followed by matched single-document untraining, seven repetitions) measured
0.450s baseline median versus 0.463s with the contracts (~3% extra time).
This is not a prediction for other corpora; scoring does not call these count
transition helpers.
