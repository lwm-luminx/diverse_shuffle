# Develop and release

## Develop

```sh
bundle install
bundle exec rake compile   # builds the Rust extension (needs a Rust toolchain)
bundle exec rspec          # specs, including the Rust engine against the Ruby one
cargo test --manifest-path ext/diverse_shuffle/Cargo.toml --no-default-features
```

## Release

Bump `DiverseShuffle::Engine::VERSION`, add a CHANGELOG entry, merge to main and run the Release workflow (or push
a `vX.Y.Z` tag). It builds the platform gems and the source gem and publishes them with RubyGems trusted publishing.

## License

MIT. Made by Love Wins Media, Inc.
