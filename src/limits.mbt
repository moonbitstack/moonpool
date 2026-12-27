// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The limits a pool holds itself to.
///
/// The preset is [`limits`]. Build another with [`Limits::new`], or update one in
/// place with `{ ..limits, size: 32 }`.
///
/// Zero means no ceiling, for `size`, for `idle` and for both ages. A caller that
/// wants nothing kept idle closes what it borrowed instead of giving it back.
#derive(Eq, Debug)
pub(all) struct Limits {
  size : Int32
  idle : Int32
  min_idle : Int32
  keep : @moondate.Span
  life : @moondate.Span
  life_jitter : Double
}

///|
pub extend Limits with Debug::{to_repr}

///|
pub extend Limits with Eq::{not_equal, equal}

///|
/// A span meaning "no limit", which is what zero is taken to mean for the two
/// ages: a resource with no maximum age is never too old.
pub let forever : @moondate.Span = @moondate.Span::new()

///|
/// The preset: ten live at once, ten of them allowed to sit idle, discarded after
/// thirty minutes idle and never by age.
///
/// Ten live is what most services settle on, and thirty minutes is long enough that
/// a warm pool survives a quiet spell. Keeping `idle` equal to `size` means a pool
/// that grew under load does not immediately throw away what it just made.
pub let limits : Limits = {
  size: 10,
  idle: 10,
  min_idle: 0,
  keep: @moondate.Span::new(minutes=30L),
  life: forever,
  life_jitter: 0.0,
}

///|
/// Limits by name, every knob with the preset's value.
pub fn Limits::new(
  size~ : Int32 = limits.size,
  idle~ : Int32 = limits.idle,
  min_idle~ : Int32 = limits.min_idle,
  keep~ : @moondate.Span = limits.keep,
  life~ : @moondate.Span = limits.life,
  life_jitter~ : Double = limits.life_jitter,
) -> Limits {
  { size, idle, min_idle, keep, life, life_jitter, }
}

///|
/// Compute a resource's lifetime in nanoseconds with negative jitter applied.
///
/// Returns `0L` when `life` is zero or negative (no maximum age). Otherwise
/// returns a value in `[life * (1 - jitter), life]` (clamped to at least `1L`).
pub fn Limits::effective_life(self : Limits, roll : Double) -> Int64 {
  if self.life.nanos <= 0L {
    return 0L
  }
  let jitter = if self.life_jitter < 0.0 {
    0.0
  } else if self.life_jitter > 1.0 {
    1.0
  } else {
    self.life_jitter
  }
  if jitter == 0.0 {
    return self.life.nanos
  }
  let r = if roll < 0.0 { 0.0 } else if roll > 1.0 { 1.0 } else { roll }
  let scale = 1.0 - jitter * (1.0 - r)
  let ns = (self.life.nanos.to_double() * scale).to_int64()
  if ns < 1L {
    1L
  } else {
    ns
  }
}

///|
/// Resolve a base `Limits` config against flat overrides using `@moonknob` precedence.
#callsite(autofill(loc))
pub fn Limits::resolve(
  config~ : Limits = limits,
  size? : Int32,
  idle? : Int32,
  min_idle? : Int32,
  keep? : @moondate.Span,
  life? : @moondate.Span,
  life_jitter? : Double,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Limits] = Ignore,
  loc~ : SourceLoc,
) -> Limits {
  let names : Array[String] = []
  let pick = fn(name : String, over : Bool) -> Bool {
    if over {
      names.push(name)
      match wins {
        Extra => true
        Base => false
      }
    } else {
      false
    }
  }
  let merged : Limits = {
    size: match size {
      Some(v) if pick("size", true) => v
      _ => config.size
    },
    idle: match idle {
      Some(v) if pick("idle", true) => v
      _ => config.idle
    },
    min_idle: match min_idle {
      Some(v) if pick("min_idle", true) => v
      _ => config.min_idle
    },
    keep: match keep {
      Some(v) if pick("keep", true) => v
      _ => config.keep
    },
    life: match life {
      Some(v) if pick("life", true) => v
      _ => config.life
    },
    life_jitter: match life_jitter {
      Some(v) if pick("life_jitter", true) => v
      _ => config.life_jitter
    },
  }
  clash.settle(
    config,
    merged,
    names,
    "Limits::resolve: config and arguments",
    loc~,
  )
}
