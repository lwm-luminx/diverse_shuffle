# Changelog

## Unreleased

## 0.1.1 (2026-12-11)

- Release the Ruby GVL (`rb_thread_call_without_gvl`) while the Rust engine places songs, after copying and validating
  inputs into owned Rust buffers, with `catch_unwind` across the C FFI boundary.
- Enforce pre-allocation input bounds (`MAX_TRACKS`, `MAX_SONGS`, `MAX_RULES`, `MAX_LOOSEN_STEPS`) and overflow-checked
  matrix indexing (`checked_mul` / `checked_add`) across both the Rust engine and `DiverseShuffle::Pool` / `Settings`.
- The source gem builds on Ruby 4.1 (tested on 4.1.0-preview2): rb-sys now compiles its stable-API bindings from the
  Ruby headers when it has no precompiled ones for that Ruby (`stable-api-compiled-fallback`).
- Docs site on GitHub Pages with sitemap, structured data and `llms.txt` index.

## 0.1.0 (2026-11-26)

- First release: greedy, MMR and DPP placement under vector and attribute rules, with loosening; a Rust engine
  (precompiled for x86_64/aarch64 Linux and x86_64/arm64 macOS) and a pure-Ruby engine that place identically.
