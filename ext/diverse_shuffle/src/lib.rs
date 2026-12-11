//! DiverseShuffle::Engine::Native: the Rust engine behind DiverseShuffle::Engine.place (lib/diverse_shuffle.rb
//! marshals the pool into plain arrays for it).

mod engine;

pub use engine::{Engine, Mode, Placement, Rng, Rule, Settings, MAX_LOOSEN_STEPS, MAX_RULES, MAX_SONGS, MAX_TRACKS};

#[cfg(feature = "ruby")]
mod ruby;
