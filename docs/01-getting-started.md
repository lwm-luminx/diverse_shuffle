# Getting started

A seeded shuffle where neighbouring songs aren't too alike. You give it songs, how far apart pairs of tracks are
(cosine distances from your vector store, say) and which attributes they share (voice, era, show), plus hard rules
over those: how far a song must be from the songs just before it, how many of the window may share an attribute,
how many songs must pass before an attribute comes back. It places every song, in an order that's the same for the
same seed.

The work runs in Rust (a native extension, precompiled for Linux and macOS on x86_64 and ARM). Where it isn't built,
a pure-Ruby engine places the songs instead, with exactly the same result: the specs hold the two engines to each
other on random pools, mode by mode, and every float is worked out in the same order on both sides.

On a 500-song pool with six rules, the Rust engine places every song in about 40 to 55 ms; the Ruby engine takes
about 1.1 s.

## Install

```ruby
gem 'diverse_shuffle'
```

## Use

```ruby
require 'diverse_shuffle'
E = DiverseShuffle::Engine

# Three tracks; four songs (two play the same track, one is a song nothing is known about).
sound = E::VectorRule.new(weight: 1.0, min_distance: 0.25, pairs: [[0, 1, 0.42], [0, 2, 0.07], [1, 2, 0.6]])
# Per track, one list of value ids per key (here one key, the show), or nil for a track with no attributes.
show = E::MatchRule.new(weight: 0.5, min_gap: 2, values: [[[7]], [[7]], [[3]]])
pool = E::Pool.new(songs: [0, 1, 2, nil], tracks: 3, rules: [sound, show])

E.place(pool, seed: 'tuesday', mode: :mmr)
# => [#<data DiverseShuffle::Engine::Placement song=1, level=0, considered=4, rejected=0>, ...]
```

`song` is an index into `pool.songs`; `level` is how far the rules had to loosen for the song to pass (0 when they
didn't); `considered` and `rejected` say how many songs were looked at for the slot and how many were ruled out.
