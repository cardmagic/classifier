# Contract-first verification

Status: Accepted

Date: 2026-12-28

## Context

Generated code is cheap to produce and expensive to review line by line.
Review effort is better spent confirming that behavior matches the rules a
change states, not reading every line that implements them. This repository
therefore reviews changes against explicit, executable contracts instead of
against prose alone.

## Decision

Critical behavior is expressed as executable contracts: preconditions,
postconditions, and invariants at a small number of high-leverage seams. For
this library the seams are:

1. Training counts and probability invariants: counts never go negative, the
   document total equals the sum of the per-category counts, and probability
   outputs match each classifier's documented scale (log probabilities for
   Bayes, probabilities that sum to about 1 for logistic regression).
2. Model serialization and loading: a saved model reloads to identical
   classifications, and corrupt or truncated input raises a defined error.
3. Tokenization: output is deterministic, contains no empty tokens, and is
   Unicode safe.

Contracts are checked with property-based tests that feed randomized inputs
rather than only hand-picked examples. Resource budgets for training and
classification run in CI. Contract files are protected so that changes to
them receive maintainer review.

Pull request review asks three questions:

1. Did a contract, schema, or public API boundary change?
2. Do the contracts match the requirement?
3. Did the harness (contracts, property tests, budgets) pass?

The contracts this repository runs today, and how to run them, are
documented in [formal-verification.md](../formal-verification.md).

## Consequences

- Review is faster because reviewers check contracts instead of every line.
- Regressions are caught by the harness instead of by users.
- Writing and maintaining contracts costs upfront effort.
- Contracts may run in development and test only unless their runtime cost
  is measured as acceptable.

Runtime checks and property tests are not proofs. Do not describe code as
formally verified unless a proof tool checked it.

## What counts as weakening a contract

A change weakens the verification posture if it does any of the following:

- Deletes or skips a contract or property test.
- Loosens a bound or tolerance.
- Narrows generated input ranges.
- Lowers the number of property-test cases.
- Raises a resource budget.
- Removes a CI job that runs the harness.
- Edits this ADR.
