# Changelog

## Unreleased

- The source gem builds on Ruby 4.1 (tested on 4.1.0-preview2): rb-sys now compiles its stable-API bindings from the
  Ruby headers when it has no precompiled ones for that Ruby (`stable-api-compiled-fallback`).

## 0.1.0 (2026-11-26)

- First release: greedy, MMR and DPP placement under vector and attribute rules, with loosening; a Rust engine
  (precompiled for x86_64/aarch64 Linux and x86_64/arm64 macOS) and a pure-Ruby engine that place identically.
