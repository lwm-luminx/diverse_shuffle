# Settings and engines

## Settings

`E::Settings.new(window: 3, compare: :window, loosen_steps: 3, loosen_factor: 0.75, mmr_k: 8, mmr_jitter: 0.15,
dpp_batch: 8)`, passed as `settings:`.

- `window`: how many songs back the hard rules and the soft score look.
- `compare`: `:window` compares distances against every song in the window, `:previous` against the one before
  only.
- `loosen_steps`, `loosen_factor`: when no song passes, the rules loosen a step at a time (distances times
  `loosen_factor` per step, one more same song allowed in the window, the gap one shorter); past the last step every
  song passes, so it never stalls.

## Engines

`DiverseShuffle::Engine.engine` says which engine `place` uses: `:native` where the extension is loaded, else
`:ruby`. Set `DIVERSE_SHUFFLE_ENGINE=ruby` to use Ruby anyway, or pass `engine: :ruby`.
