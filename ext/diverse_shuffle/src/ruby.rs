//! The Ruby glue: DiverseShuffle::Engine::Native.place.

use crate::engine::{has_uniform_keys, Engine, Mode, Rule, Settings};
use magnus::{function, prelude::*, Error, RArray, RString, Ruby};

type Pairs = Vec<(i64, i64, f64)>;
type Values = Vec<Option<Vec<Vec<i64>>>>;
/// [kind (0 vector, 1 match), weight, min_distance, max_same_in_window (-1), min_gap (-1), pairs, values]
type RuleRow = (i64, f64, Option<f64>, i64, i64, Pairs, Values);
/// [window, compare previous?, loosen_steps, loosen_factor, mmr_k, mmr_jitter, dpp_batch]
type SettingsRow = (i64, bool, i64, f64, i64, f64, i64);

fn argument_error(ruby: &Ruby, message: impl Into<String>) -> Error {
    Error::new(ruby.exception_arg_error(), message.into())
}

fn not_nan(ruby: &Ruby, value: f64, name: &str) -> Result<f64, Error> {
    if value.is_nan() {
        Err(argument_error(ruby, format!("{name} must not be NaN")))
    } else {
        Ok(value)
    }
}

fn at_least(ruby: &Ruby, value: i64, floor: i64, name: &str) -> Result<usize, Error> {
    if value < floor {
        return Err(argument_error(ruby, format!("{name} must be at least {floor}")));
    }
    usize::try_from(value).map_err(|_| argument_error(ruby, format!("{name} out of range")))
}

fn optional_limit(ruby: &Ruby, value: i64, name: &str) -> Result<Option<i64>, Error> {
    if value < -1 {
        Err(argument_error(ruby, format!("{name} must not be negative")))
    } else {
        Ok((value >= 0).then_some(value))
    }
}

fn track(ruby: &Ruby, index: i64, tracks: usize) -> Result<usize, Error> {
    usize::try_from(index)
        .ok()
        .filter(|&index| index < tracks)
        .ok_or_else(|| argument_error(ruby, format!("track {index} out of range")))
}

fn rule(ruby: &Ruby, row: RuleRow, tracks: usize) -> Result<Rule, Error> {
    let (kind, weight, min_distance, max_same, min_gap, pairs, values) = row;
    let weight = not_nan(ruby, weight, "weight")?;
    let min_distance = min_distance.map(|d| not_nan(ruby, d, "min_distance")).transpose()?;
    match kind {
        0 => {
            let pairs = pairs
                .into_iter()
                .map(|(a, b, distance)| {
                    Ok((track(ruby, a, tracks)?, track(ruby, b, tracks)?, not_nan(ruby, distance, "distance")?))
                })
                .collect::<Result<Vec<_>, Error>>()?;
            Ok(Rule::vector(weight, min_distance, tracks, &pairs))
        }
        1 => {
            if values.len() != tracks {
                return Err(argument_error(ruby, "a MatchRule needs values for every track"));
            }
            if !has_uniform_keys(&values) {
                return Err(argument_error(ruby, "every track of a MatchRule needs the same keys"));
            }
            let max_same = optional_limit(ruby, max_same, "max_same_in_window")?;
            let min_gap = optional_limit(ruby, min_gap, "min_gap")?;
            Ok(Rule::matching(weight, max_same, min_gap, values))
        }
        _ => Err(argument_error(ruby, "rule kind must be 0 or 1")),
    }
}

const MAX_TRACKS: usize = 10_000;
type PlacementRows = Vec<(usize, usize, usize, usize)>;

struct PlaceJob<'a> {
    songs: &'a [Option<usize>],
    tracks: usize,
    rules: &'a [Rule],
    settings: &'a Settings,
    seed: &'a [u8],
    mode: Mode,
    result: Option<Result<PlacementRows, String>>,
}

extern "C" fn run_place_without_gvl(data: *mut std::ffi::c_void) -> *mut std::ffi::c_void {
    // SAFETY: `data` points to a live `PlaceJob` on the caller's stack for the duration of
    // `rb_thread_call_without_gvl`. No Ruby APIs are touched while the GVL is released.
    let job = unsafe { &mut *(data as *mut PlaceJob<'_>) };
    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        Engine::new(job.songs, job.tracks, job.rules, job.settings, job.seed)
            .place(job.mode)
            .into_iter()
            .map(|p| (p.song, p.level, p.considered, p.rejected))
            .collect()
    }));
    job.result = Some(outcome.map_err(|_| "diverse_shuffle native engine panicked".to_string()));
    std::ptr::null_mut()
}

fn place(
    ruby: &Ruby,
    songs: Vec<i64>,
    tracks: i64,
    rules: RArray,
    settings: SettingsRow,
    seed: RString,
    mode: i64,
) -> Result<Vec<(usize, usize, usize, usize)>, Error> {
    let tracks = usize::try_from(tracks).map_err(|_| argument_error(ruby, "tracks must not be negative"))?;
    if tracks > MAX_TRACKS {
        return Err(argument_error(ruby, format!("tracks must be at most {MAX_TRACKS}")));
    }
    let songs = songs
        .into_iter()
        .map(|index| if index < 0 { Ok(None) } else { track(ruby, index, tracks).map(Some) })
        .collect::<Result<Vec<_>, Error>>()?;
    let rules = rules
        .into_iter()
        .map(|row| rule(ruby, RuleRow::try_convert(row)?, tracks))
        .collect::<Result<Vec<_>, Error>>()?;
    let (window, compare_previous, loosen_steps, loosen_factor, mmr_k, mmr_jitter, dpp_batch) = settings;
    let settings = Settings {
        window: at_least(ruby, window, 0, "window")?,
        compare_previous,
        loosen_steps: at_least(ruby, loosen_steps, 0, "loosen_steps")?,
        loosen_factor: not_nan(ruby, loosen_factor, "loosen_factor")?,
        mmr_k: at_least(ruby, mmr_k, 1, "mmr_k")?,
        mmr_jitter: not_nan(ruby, mmr_jitter, "mmr_jitter")?,
        dpp_batch: at_least(ruby, dpp_batch, 1, "dpp_batch")?,
    };
    let mode = match mode {
        0 => Mode::Greedy,
        1 => Mode::Mmr,
        2 => Mode::Dpp,
        _ => return Err(argument_error(ruby, "mode must be 0, 1 or 2")),
    };
    // SAFETY: the seed's bytes are copied before releasing the GVL or running any Ruby code.
    let seed = unsafe { seed.as_slice() }.to_vec();
    let mut job =
        PlaceJob { songs: &songs, tracks, rules: &rules, settings: &settings, seed: &seed, mode, result: None };
    // SAFETY: `run_place_without_gvl` only reads/writes `job` (pure Rust data) and never calls Ruby.
    unsafe {
        rb_sys::rb_thread_call_without_gvl(
            Some(run_place_without_gvl),
            (&mut job as *mut PlaceJob<'_>).cast(),
            None,
            std::ptr::null_mut(),
        );
    }
    job.result
        .unwrap_or_else(|| Err("diverse_shuffle native engine returned no result".to_string()))
        .map_err(|msg| Error::new(ruby.exception_runtime_error(), msg))
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let engine = ruby.define_module("DiverseShuffle")?.define_module("Engine")?;
    let native = engine.define_module("Native")?;
    native.define_module_function("place", function!(place, 6))?;
    Ok(())
}
