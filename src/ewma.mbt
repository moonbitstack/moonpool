// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Configuration for [`PeakEwma`] latency-aware load balancing.
#derive(Eq, Debug)
pub(all) struct EwmaConfig {
  decay : @moondate.Span
  penalty : @moondate.Span
  default_rtt : @moondate.Span
}

///|
pub extend EwmaConfig with Debug::{to_repr}

///|
pub extend EwmaConfig with Eq::{not_equal, equal}

///|
/// Preset configuration: 10s decay window, 50ms failure penalty, 1ms initial RTT.
pub let ewma_config : EwmaConfig = {
  decay: @moondate.Span::new(seconds=10L),
  penalty: @moondate.Span::new(millis=50L),
  default_rtt: @moondate.Span::new(millis=1L),
}

///|
pub fn EwmaConfig::new(
  decay~ : @moondate.Span = ewma_config.decay,
  penalty~ : @moondate.Span = ewma_config.penalty,
  default_rtt~ : @moondate.Span = ewma_config.default_rtt,
) -> EwmaConfig {
  { decay, penalty, default_rtt, }
}

///|
/// Resolve a base `EwmaConfig` against flat overrides using `@moonknob` precedence.
#callsite(autofill(loc))
pub fn EwmaConfig::resolve(
  config~ : EwmaConfig = ewma_config,
  decay? : @moondate.Span,
  penalty? : @moondate.Span,
  default_rtt? : @moondate.Span,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[EwmaConfig] = Ignore,
  loc~ : SourceLoc,
) -> EwmaConfig {
  let names : Array[String] = []
  let pick = fn(name : String) -> Bool {
    names.push(name)
    match wins {
      Extra => true
      Base => false
    }
  }
  let merged : EwmaConfig = {
    decay: match decay {
      Some(v) if pick("decay") => v
      _ => config.decay
    },
    penalty: match penalty {
      Some(v) if pick("penalty") => v
      _ => config.penalty
    },
    default_rtt: match default_rtt {
      Some(v) if pick("default_rtt") => v
      _ => config.default_rtt
    },
  }
  clash.settle(
    config,
    merged,
    names,
    "EwmaConfig::resolve: config and arguments",
    loc~,
  )
}

///|
/// Power-of-Two-Choices (P2C) load balancer weighted by Peak EWMA latency.
///
/// Each node's instantaneous load score is `ewma_rtt * (inflight + 1)`. Spikes
/// jump immediately to the observed latency and decay exponentially with time
/// constant `decay`, while failures inject `penalty` so slow or broken backends
/// are bypassed within a few samples.
struct PeakEwma {
  config : EwmaConfig
  ewma : Array[Double]
  last_ns : Array[Int64]
  inflight : Array[Int32]
}

///|
pub fn PeakEwma::new(
  count : Int32,
  config~ : EwmaConfig = ewma_config,
  now~ : Int64 = 0L,
) -> PeakEwma {
  let init_rtt = if config.default_rtt.nanos > 0L {
    config.default_rtt.nanos.to_double()
  } else {
    1.0
  }
  let n = if count > 0 { count } else { 0 }
  let ewma : Array[Double] = []
  let last_ns : Array[Int64] = []
  let inflight : Array[Int32] = []
  for i = 0; i < n; i = i + 1 {
    ewma.push(init_rtt)
    last_ns.push(now)
    inflight.push(0)
  }
  { config, ewma, last_ns, inflight, }
}

///|
pub fn PeakEwma::node_count(self : PeakEwma) -> Int32 {
  self.ewma.length()
}

///|
pub fn PeakEwma::ensure(
  self : PeakEwma,
  count : Int32,
  now~ : Int64 = 0L,
) -> Unit {
  let init_rtt = if self.config.default_rtt.nanos > 0L {
    self.config.default_rtt.nanos.to_double()
  } else {
    1.0
  }
  while self.ewma.length() < count {
    self.ewma.push(init_rtt)
    self.last_ns.push(now)
    self.inflight.push(0)
  }
}

///|
pub fn PeakEwma::acquire(self : PeakEwma, index : Int32) -> Unit {
  if index >= 0 && index < self.inflight.length() {
    self.inflight[index] += 1
  }
}

///|
pub fn PeakEwma::release(
  self : PeakEwma,
  index : Int32,
  rtt_ns : Int64,
  ok : Bool,
  now : Int64,
) -> Unit {
  if index < 0 || index >= self.ewma.length() {
    return
  }
  if self.inflight[index] > 0 {
    self.inflight[index] -= 1
  }
  let observed = if rtt_ns > 0L { rtt_ns.to_double() } else { 1.0 }
  let sample = if ok {
    observed
  } else {
    observed + self.config.penalty.nanos.to_double()
  }
  let prev = self.ewma[index]
  let tau = if self.config.decay.nanos > 0L {
    self.config.decay.nanos.to_double()
  } else {
    1.0
  }
  let dt = if now > self.last_ns[index] {
    (now - self.last_ns[index]).to_double()
  } else {
    0.0
  }
  let next = if sample > prev {
    sample
  } else {
    let w = @math.exp(-dt / tau)
    sample * (1.0 - w) + prev * w
  }
  self.ewma[index] = next
  if now > self.last_ns[index] {
    self.last_ns[index] = now
  }
}

///|
pub fn PeakEwma::ewma_of(self : PeakEwma, index : Int32) -> Double {
  if index >= 0 && index < self.ewma.length() {
    self.ewma[index]
  } else {
    0.0
  }
}

///|
pub fn PeakEwma::inflight_of(self : PeakEwma, index : Int32) -> Int32 {
  if index >= 0 && index < self.inflight.length() {
    self.inflight[index]
  } else {
    0
  }
}

///|
/// Instantaneous congestion score `ewma * (inflight + 1)` for node `index`.
pub fn PeakEwma::score(self : PeakEwma, index : Int32, now : Int64) -> Double {
  if index < 0 || index >= self.ewma.length() {
    return 1.0e300
  }
  let tau = if self.config.decay.nanos > 0L {
    self.config.decay.nanos.to_double()
  } else {
    1.0
  }
  let dt = if now > self.last_ns[index] {
    (now - self.last_ns[index]).to_double()
  } else {
    0.0
  }
  let floor_rtt = if self.config.default_rtt.nanos > 0L {
    self.config.default_rtt.nanos.to_double()
  } else {
    1.0
  }
  let w = @math.exp(-dt / tau)
  let decayed = self.ewma[index] * w + floor_rtt * (1.0 - w)
  decayed * (self.inflight[index].to_double() + 1.0)
}

///|
/// Choose between two random candidate indices drawn from `first` and `second`
/// in `[0, 1)` by comparing their Peak EWMA load scores.
pub fn PeakEwma::pick(
  self : PeakEwma,
  count : Int32,
  now : Int64,
  first~ : Double,
  second~ : Double,
) -> Int32 {
  if count <= 0 {
    return -1
  }
  self.ensure(count, now~)
  if count == 1 {
    return 0
  }
  let a = slot(first, count)
  let mut b = slot(second, count)
  if b == a {
    b = (a + 1) % count
  }
  if self.score(b, now) < self.score(a, now) {
    b
  } else {
    a
  }
}

///|
pub impl Balancer for PeakEwma with fn pick_node(
  self,
  count : Int32,
  key~ : UInt64,
  now~ : Int64,
  roll~ : Double,
) -> Int32 {
  let second_bits = (key * 2862933555777941757UL + 1UL) >> 33
  let second = second_bits.to_double() / 2147483648.0
  self.pick(count, now, first=roll, second~)
}

///|
pub impl Balancer for PeakEwma with fn on_feedback(
  self,
  index : Int32,
  rtt_ns : Int64,
  ok : Bool,
  now : Int64,
) -> Unit {
  self.release(index, rtt_ns, ok, now)
}
