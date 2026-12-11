//! The Ruby glue: DiverseShuffle::Engine::Native.place.

use crate::engine::{
    has_uniform_keys, matrix_len, matrix_slot, Engine, Mode, Placement, Rule, Settings, MAX_LOOSEN_STEPS, MAX_RULES,
    MAX_SONGS, MAX_TRACKS,
};
use magnus::{function, prelude::*, Error, RArray, RString, Ruby};
use std::any::Any;
use std::ffi::c_void;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;

const MAX_PAIRS: usize = MAX_TRACKS * MAX_TRACKS;
const MAX_MATCH_KEYS: usize = 256;
const MAX_VALUES_PER_KEY: usize = MAX_TRACKS;
const MAX_SEED_BYTES: usize = 1_048_576;

type Values = Vec<Option<Vec<Vec<i64>>>>;
/// [kind (0 vector, 1 match), weight, min_distance, max_same_in_window (-1), min_gap (-1), pairs, values]
type RawRuleRow = (i64, f64, Option<f64>, i64, i64, RArray, RArray);
/// [window, compare previous?, loosen_steps, loosen_factor, mmr_k, mmr_jitter, dpp_batch]
type SettingsRow = (i64, bool, i64, f64, i64, f64, i64);

fn argument_error(ruby: &Ruby, message: impl Into<String>) -> Error {
    Error::new(ruby.exception_arg_error(), message.into())
}

fn runtime_error(ruby: &Ruby, message: impl Into<String>) -> Error {
    Error::new(ruby.exception_runtime_error(), message.into())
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

fn between_bounds(ruby: &Ruby, value: i64, floor: i64, ceiling: usize, name: &str) -> Result<usize, Error> {
    let parsed = at_least(ruby, value, floor, name)?;
    if parsed > ceiling {
        return Err(argument_error(ruby, format!("{name} must be at most {ceiling}")));
    }
    Ok(parsed)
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

fn copy_values(ruby: &Ruby, raw_values: RArray, tracks: usize) -> Result<Values, Error> {
    if raw_values.len() != tracks {
        return Err(argument_error(ruby, "a MatchRule needs values for every track"));
    }
    let mut values = Vec::with_capacity(tracks);
    for entry in raw_values.into_iter() {
        if entry.is_nil() {
            values.push(None);
            continue;
        }
        let raw_keys = RArray::try_convert(entry)?;
        if raw_keys.len() > MAX_MATCH_KEYS {
            return Err(argument_error(ruby, format!("a MatchRule may have at most {MAX_MATCH_KEYS} keys")));
        }
        let mut keys = Vec::with_capacity(raw_keys.len());
        for raw_ids in raw_keys.into_iter() {
            let raw_ids = RArray::try_convert(raw_ids)?;
            if raw_ids.len() > MAX_VALUES_PER_KEY {
                return Err(argument_error(
                    ruby,
                    format!("a MatchRule key may have at most {MAX_VALUES_PER_KEY} values"),
                ));
            }
            let mut ids = Vec::with_capacity(raw_ids.len());
            for id in raw_ids.into_iter() {
                ids.push(i64::try_convert(id)?);
            }
            keys.push(ids);
        }
        values.push(Some(keys));
    }
    Ok(values)
}

fn rule(ruby: &Ruby, row: RawRuleRow, tracks: usize) -> Result<Rule, Error> {
    let (kind, weight, min_distance, max_same, min_gap, pairs, raw_values) = row;
    let weight = not_nan(ruby, weight, "weight")?;
    let min_distance = min_distance.map(|d| not_nan(ruby, d, "min_distance")).transpose()?;
    match kind {
        0 => {
            let len = matrix_len(tracks)
                .ok_or_else(|| argument_error(ruby, format!("tracks must be at most {MAX_TRACKS}")))?;
            if pairs.len() > MAX_PAIRS {
                return Err(argument_error(ruby, format!("pairs must have at most {MAX_PAIRS} items")));
            }
            let mut matrix = vec![None; len];
            for entry in pairs.into_iter() {
                let (a, b, distance) = <(i64, i64, f64)>::try_convert(entry)?;
                let a = track(ruby, a, tracks)?;
                let b = track(ruby, b, tracks)?;
                let distance = not_nan(ruby, distance, "distance")?;
                let ab =
                    matrix_slot(tracks, a, b).ok_or_else(|| argument_error(ruby, "track matrix index overflow"))?;
                let ba =
                    matrix_slot(tracks, b, a).ok_or_else(|| argument_error(ruby, "track matrix index overflow"))?;
                matrix[ab] = Some(distance);
                matrix[ba].get_or_insert(distance);
            }
            Ok(Rule::vector_from_matrix(weight, min_distance, tracks, matrix))
        }
        1 => {
            let values = copy_values(ruby, raw_values, tracks)?;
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

struct WithoutGvl<F, R> {
    work: Option<F>,
    result: Option<Result<R, Box<dyn Any + Send>>>,
}

unsafe extern "C" fn run_without_gvl<F, R>(data: *mut c_void) -> *mut c_void
where
    F: FnOnce() -> R,
{
    let state = unsafe { &mut *(data as *mut WithoutGvl<F, R>) };
    if let Some(work) = state.work.take() {
        state.result = Some(catch_unwind(AssertUnwindSafe(work)));
    }
    ptr::null_mut()
}

fn panic_message(payload: Box<dyn Any + Send>) -> String {
    if let Some(s) = payload.downcast_ref::<&str>() {
        (*s).to_string()
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else {
        "unexpected engine panic".to_string()
    }
}

fn without_gvl<F>(ruby: &Ruby, work: F) -> Result<Vec<Placement>, Error>
where
    F: FnOnce() -> Vec<Placement> + Send,
{
    let mut state = WithoutGvl { work: Some(work), result: None };
    // SAFETY: `work` only touches owned Rust buffers copied before releasing the GVL and makes no Ruby API calls;
    // any panic is caught before crossing the C FFI boundary.
    unsafe {
        rb_sys::rb_thread_call_without_gvl(
            Some(run_without_gvl::<F, Vec<Placement>>),
            (&mut state as *mut WithoutGvl<F, Vec<Placement>>).cast::<c_void>(),
            None,
            ptr::null_mut(),
        );
    }
    match state.result {
        Some(Ok(placements)) => Ok(placements),
        Some(Err(payload)) => Err(runtime_error(ruby, format!("diverse_shuffle panicked: {}", panic_message(payload)))),
        None => Err(runtime_error(ruby, "diverse_shuffle interrupted before running")),
    }
}

fn place(
    ruby: &Ruby,
    songs: RArray,
    tracks: i64,
    rules: RArray,
    settings: SettingsRow,
    seed: RString,
    mode: i64,
) -> Result<Vec<(usize, usize, usize, usize)>, Error> {
    if tracks < 0 {
        return Err(argument_error(ruby, "tracks must not be negative"));
    }
    let tracks = usize::try_from(tracks)
        .ok()
        .filter(|&count| matrix_len(count).is_some())
        .ok_or_else(|| argument_error(ruby, format!("tracks must be at most {MAX_TRACKS}")))?;
    if songs.len() > MAX_SONGS {
        return Err(argument_error(ruby, format!("songs must have at most {MAX_SONGS} items")));
    }
    if rules.len() > MAX_RULES {
        return Err(argument_error(ruby, format!("rules must have at most {MAX_RULES} items")));
    }
    let mut owned_songs = Vec::with_capacity(songs.len());
    for entry in songs.into_iter() {
        let index = i64::try_convert(entry)?;
        owned_songs.push(if index < 0 { None } else { Some(track(ruby, index, tracks)?) });
    }
    let mut owned_rules = Vec::with_capacity(rules.len());
    for row in rules.into_iter() {
        owned_rules.push(rule(ruby, RawRuleRow::try_convert(row)?, tracks)?);
    }
    let (window, compare_previous, loosen_steps, loosen_factor, mmr_k, mmr_jitter, dpp_batch) = settings;
    let settings = Settings {
        window: at_least(ruby, window, 0, "window")?,
        compare_previous,
        loosen_steps: between_bounds(ruby, loosen_steps, 0, MAX_LOOSEN_STEPS, "loosen_steps")?,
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
    // SAFETY: the seed's bytes are copied into an owned Vec while holding the GVL, before any Ruby code can run.
    let seed = unsafe {
        let bytes = seed.as_slice();
        if bytes.len() > MAX_SEED_BYTES {
            return Err(argument_error(ruby, format!("seed must be at most {MAX_SEED_BYTES} bytes")));
        }
        bytes.to_vec()
    };
    let placements =
        without_gvl(ruby, move || Engine::new(&owned_songs, tracks, &owned_rules, &settings, &seed).place(mode))?;
    Ok(placements.into_iter().map(|p| (p.song, p.level, p.considered, p.rejected)).collect())
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let engine = ruby.define_module("DiverseShuffle")?.define_module("Engine")?;
    let native = engine.define_module("Native")?;
    native.define_module_function("place", function!(place, 6))?;
    Ok(())
}
