# Issue #214 ablations (2026-12-06)

Runs that separate the three LSI changes in #214: the native SVD fix, training
on the full splits, and the nearest-neighbor vote. All runs used
`benchmarks/run.rb --load-checkout --algorithms lsi` with seed 42, Ruby 3.3.14,
the native backend, on one 8-CPU Linux box. Bayes and LogisticRegression were
not rerun; this change does not touch them.

| File | Commit | LSI training | Vote |
| --- | --- | --- | --- |
| `cap500-sum-vote` | 1ea8b63 | 500-document cap (as in #211) | `:sum` (2.7.2 rule) |
| `cap500-nearest-vote` | 8af43b6 | 500-document cap | `:nearest`, 3 neighbors |
| `full-sum-vote-sms` | 1ea8b63 | full SMS split | `:sum` |
| `full-sum-vote-20ng` | 1ea8b63 | full 20NG split | `:sum` |

The full-split `:nearest` SMS results are the headline files one directory
up, `2026-12-06-classifier-checkout-8af43b6-sms.json` and `.md` (renamed from
the harness's stem with an `-sms` suffix, because each dataset runs as its own
process and both would get the same name).
`full-sum-vote-sms` reports "uncommitted changes" because bundler had
written untracked gem files under `benchmarks/` in that checkout; no tracked
file differed from 1ea8b63.

## How the vote rule was chosen

`vote_cv.rb` scores candidate vote rules by cross-validation on the training
split only; the test split is never loaded into a fold. It builds one index
per fold (with the 1ea8b63 code) and compares raw dot product against cosine
similarity, and summing over the 30% cutoff window, class-size-normalized
sums, and the top 1, 3, 5, 10, 25, or 50 neighbors (similarity-weighted or
counted). SMS used all 5 folds; 20NG used the first 2 of 5 folds because each
9,000-document fold index takes about 20 minutes to build.

The rule chosen was the one with the highest mean macro-F1 across the two
datasets: cosine similarity, similarity-weighted, 3 neighbors
(SMS 0.9056, 20NG 0.8059). See `vote-cv-sms.txt` and `vote-cv-20ng.txt`.

    ruby vote_cv.rb /path/to/classifier sms 5
    ruby vote_cv.rb /path/to/classifier 20ng 5 2
