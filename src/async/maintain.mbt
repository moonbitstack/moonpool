// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Configuration for [`PoolMaintainer`] background eviction, probing, and
/// `min_idle` replenishment.
#derive(Eq, Debug)
pub(all) struct MaintainConfig {
  interval : @moondate.Span
  jitter : Double
  test_while_idle : Bool
  warmup_batch : Int32
}

///|
pub extend MaintainConfig with Debug::{to_repr}

///|
pub extend MaintainConfig with Eq::{not_equal, equal}

///|
pub let maintain_config : MaintainConfig = {
  interval: @moondate.Span::new(seconds=30L),
  jitter: 0.1,
  test_while_idle: true,
  warmup_batch: 4,
}

///|
pub fn MaintainConfig::new(
  interval~ : @moondate.Span = maintain_config.interval,
  jitter~ : Double = maintain_config.jitter,
  test_while_idle~ : Bool = maintain_config.test_while_idle,
  warmup_batch~ : Int32 = maintain_config.warmup_batch,
) -> MaintainConfig {
  { interval, jitter, test_while_idle, warmup_batch, }
}

///|
#callsite(autofill(loc))
pub fn MaintainConfig::resolve(
  config~ : MaintainConfig = maintain_config,
  interval? : @moondate.Span,
  jitter? : Double,
  test_while_idle? : Bool,
  warmup_batch? : Int32,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[MaintainConfig] = Ignore,
  loc~ : SourceLoc,
) -> MaintainConfig {
  let names : Array[String] = []
  let pick = fn(name : String) -> Bool {
    names.push(name)
    match wins {
      Extra => true
      Base => false
    }
  }
  let merged : MaintainConfig = {
    interval: match interval {
      Some(v) if pick("interval") => v
      _ => config.interval
    },
    jitter: match jitter {
      Some(v) if pick("jitter") => v
      _ => config.jitter
    },
    test_while_idle: match test_while_idle {
      Some(v) if pick("test_while_idle") => v
      _ => config.test_while_idle
    },
    warmup_batch: match warmup_batch {
      Some(v) if pick("warmup_batch") => v
      _ => config.warmup_batch
    },
  }
  clash.settle(
    config,
    merged,
    names,
    "MaintainConfig::resolve: config and arguments",
    loc~,
  )
}

///|
/// Summary of a single [`PoolMaintainer::tick`] sweep.
#derive(Eq, Debug)
pub(all) struct MaintainReport {
  evicted : Int32
  probed : Int32
  dropped : Int32
  warmed : Int32
}

///|
pub extend MaintainReport with Debug::{to_repr}

///|
pub extend MaintainReport with Eq::{not_equal, equal}

///|
/// Periodic housekeeper that evicts expired idle entries, optionally validates
/// idle entries, and replenishes the pool up to `min_idle`.
struct PoolMaintainer[T] {
  pool : AsyncPool[T]
  config : MaintainConfig
}

///|
pub fn[T] PoolMaintainer::new(
  pool : AsyncPool[T],
  config~ : MaintainConfig = maintain_config,
) -> PoolMaintainer[T] {
  { pool, config, }
}

///|
/// Execute one maintenance sweep immediately.
pub async fn[T] PoolMaintainer::tick(
  self : PoolMaintainer[T],
  roll~ : Double = 0.5,
) -> MaintainReport {
  if self.pool.is_closed() {
    return { evicted: 0, probed: 0, dropped: 0, warmed: 0, }
  }
  let evicted = self.pool.evict()
  let mut probed = 0
  let mut dropped = 0
  if self.config.test_while_idle && self.pool.health is Some(check) {
    let to_probe = self.pool.idle()
    for i = 0; i < to_probe; i = i + 1 {
      let ts = (self.pool.now)()
      match self.pool.pool.take(ts, roll~) {
        @moonpool.Ready(item) => {
          probed += 1
          let ok = check(item) catch { _ => false }
          if ok {
            ignore(self.pool.pool.give(item, (self.pool.now)()))
          } else {
            dropped += 1
            self.pool.pool.drop(item)
            self.pool.destroy_item(item)
          }
        }
        @moonpool.Stale(item) => self.pool.destroy_item(item)
        @moonpool.Make => {
          self.pool.pool.unmade(ts, roll~)
          break
        }
        @moonpool.Wait | @moonpool.Later(_) | @moonpool.Shed => break
      }
    }
  }
  let mut warmed = 0
  let deficit = self.pool.deficit()
  let batch = if self.config.warmup_batch > 0 &&
    deficit > self.config.warmup_batch {
    self.config.warmup_batch
  } else {
    deficit
  }
  for i = 0; i < batch; i = i + 1 {
    if self.pool.is_closed() || self.pool.deficit() <= 0 {
      break
    }
    let res : Result[T, Error] = Ok((self.pool.create)()) catch { e => Err(e) }
    match res {
      Ok(item) => {
        let now_ns = (self.pool.now)()
        if self.pool.pool.warm(item, now_ns, roll~) {
          self.pool.wake_one()
          warmed += 1
        } else {
          self.pool.destroy_item(item)
          break
        }
      }
      Err(_) => break
    }
  }
  { evicted, probed, dropped, warmed, }
}

///|
/// Run maintenance sweeps repeatedly with jittered intervals until `stop()`
/// returns `true` or the pool is closed.
pub async fn[T] PoolMaintainer::run(
  self : PoolMaintainer[T],
  stop : () -> Bool,
  sleep? : async (Int64) -> Unit,
  roll? : () -> Double,
) -> Unit {
  let sleep_fn = sleep.unwrap_or(self.pool.sleep)
  let roll_fn = roll.unwrap_or(fn() { 0.5 })
  let base_ns = if self.config.interval.nanos > 0L {
    self.config.interval.nanos
  } else {
    1_000_000_000L
  }
  let jitter = if self.config.jitter < 0.0 {
    0.0
  } else if self.config.jitter > 1.0 {
    1.0
  } else {
    self.config.jitter
  }
  while !stop() && !self.pool.is_closed() {
    let r = roll_fn()
    let clamped = if r < 0.0 { 0.0 } else if r > 1.0 { 1.0 } else { r }
    let delay = (base_ns.to_double() * (1.0 - jitter * (1.0 - clamped))).to_int64()
    sleep_fn(if delay > 0L { delay } else { 1L })
    if stop() || self.pool.is_closed() {
      break
    }
    ignore(self.tick(roll=clamped))
  }
}
