# Modes and rules

## Modes

- `:greedy` takes, for each slot, the first song in shuffled order that passes every hard rule.
- `:mmr` takes the best of the first `mmr_k` passing songs by soft score (how far the song sits from the window
  before it, weighted per rule), plus up to `mmr_jitter` of randomness.
- `:dpp` picks spread-out sets of `dpp_batch` songs (greedy MAP inference for a determinantal point process, with
  incremental Cholesky), then places each set with the greedy rules.

## Rules

- `VectorRule.new(weight:, pairs:, min_distance: nil)`: `pairs` are `[track, track, distance]`. A song must be at
  least `min_distance` from the songs it's compared with. A pair with no distance is unknown and never rules a song
  out.
- `MatchRule.new(weight:, values:, max_same_in_window: nil, min_gap: nil)`: two songs are the same when they share a
  value on every key. Fewer than `max_same_in_window` songs of the window may be the same, and none of the last
  `min_gap`.
