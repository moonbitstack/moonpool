// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Errors raised by [`AsyncPool`] when an acquisition cannot be satisfied.
#derive(Eq, Debug)
pub(all) suberror PoolError {
  Closed
  Shed
  Timeout
  Exhausted
}

///|
pub impl Show for PoolError with fn output(self, logger) {
  match self {
    Closed => logger.write_string("Closed")
    Shed => logger.write_string("Shed")
    Timeout => logger.write_string("Timeout")
    Exhausted => logger.write_string("Exhausted")
  }
}

///|
pub extend PoolError with Show::{output, to_string}

///|
pub impl @moonward.ErrorClassified for PoolError with fn error_class(self) {
  match self {
    Closed => @moonward.Broken
    Shed | Timeout | Exhausted => @moonward.Exceeded
  }
}

///|
pub extend PoolError with @moonward.ErrorClassified::{error_class}

///|
/// Ordering policy for callers waiting on a saturated [`AsyncPool`].
#derive(Eq, Debug)
pub(all) enum QueueFairness {
  Fifo
  Lifo
}

///|
pub extend QueueFairness with Debug::{to_repr}

///|
pub extend QueueFairness with Eq::{not_equal, equal}

///|
/// Configuration for [`AsyncPool`], resolvable via `@moonknob`.
pub(all) struct AsyncPoolConfig {
  limits : @moonpool.Limits
  ward : @moonpool.Ward
  wait_timeout : @moondate.Span?
  max_waiters : Int32
  fairness : QueueFairness
}

///|
pub let async_pool_config : AsyncPoolConfig = {
  limits: @moonpool.limits,
  ward: @moonpool.ward,
  wait_timeout: None,
  max_waiters: 0,
  fairness: Fifo,
}

///|
pub fn AsyncPoolConfig::new(
  limits~ : @moonpool.Limits = async_pool_config.limits,
  ward~ : @moonpool.Ward = async_pool_config.ward,
  wait_timeout? : @moondate.Span,
  max_waiters~ : Int32 = async_pool_config.max_waiters,
  fairness~ : QueueFairness = async_pool_config.fairness,
) -> AsyncPoolConfig {
  { limits, ward, wait_timeout, max_waiters, fairness, }
}

///|
#callsite(autofill(loc))
pub fn AsyncPoolConfig::resolve(
  config~ : AsyncPoolConfig = async_pool_config,
  limits? : @moonpool.Limits,
  ward? : @moonpool.Ward,
  wait_timeout? : @moondate.Span,
  max_waiters? : Int32,
  fairness? : QueueFairness,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[AsyncPoolConfig] = Ignore,
  loc~ : SourceLoc,
) -> AsyncPoolConfig {
  let names : Array[String] = []
  let pick = fn(name : String) -> Bool {
    names.push(name)
    match wins {
      Extra => true
      Base => false
    }
  }
  let merged : AsyncPoolConfig = {
    limits: match limits {
      Some(v) if pick("limits") => v
      _ => config.limits
    },
    ward: match ward {
      Some(v) if pick("ward") => v
      _ => config.ward
    },
    wait_timeout: match wait_timeout {
      Some(v) if pick("wait_timeout") => Some(v)
      _ => config.wait_timeout
    },
    max_waiters: match max_waiters {
      Some(v) if pick("max_waiters") => v
      _ => config.max_waiters
    },
    fairness: match fairness {
      Some(v) if pick("fairness") => v
      _ => config.fairness
    },
  }
  clash.settle(
    config,
    merged,
    names,
    "AsyncPoolConfig::resolve: config and arguments",
    loc~,
  )
}

///|
priv struct Waiter {
  cond : @masync.CondVar
  mut cancelled : Bool
}

///|
priv struct WaitRing {
  mut buf : Array[Waiter?]
  mut head : Int32
  mut len : Int32
}

///|
fn WaitRing::new() -> WaitRing {
  { buf: [], head: 0, len: 0, }
}

///|
fn WaitRing::grow(self : WaitRing) -> Unit {
  let old_cap = self.buf.length()
  let new_cap = if old_cap == 0 { 8 } else { old_cap * 2 }
  let next : Array[Waiter?] = []
  for i = 0; i < new_cap; i = i + 1 {
    next.push(None)
  }
  for i = 0; i < self.len; i = i + 1 {
    next[i] = self.buf[(self.head + i) % old_cap]
  }
  self.buf = next
  self.head = 0
}

///|
fn WaitRing::push(self : WaitRing, w : Waiter) -> Unit {
  if self.len == self.buf.length() {
    self.grow()
  }
  let cap = self.buf.length()
  let tail = (self.head + self.len) % cap
  self.buf[tail] = Some(w)
  self.len += 1
}

///|
fn WaitRing::pop_front(self : WaitRing) -> Waiter? {
  if self.len == 0 {
    return None
  }
  let cap = self.buf.length()
  let item = self.buf[self.head]
  self.buf[self.head] = None
  self.head = (self.head + 1) % cap
  self.len -= 1
  item
}

///|
fn WaitRing::pop_back(self : WaitRing) -> Waiter? {
  if self.len == 0 {
    return None
  }
  let cap = self.buf.length()
  let idx = (self.head + self.len - 1) % cap
  let item = self.buf[idx]
  self.buf[idx] = None
  self.len -= 1
  item
}
