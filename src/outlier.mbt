// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Configuration for [`OutlierDetector`] (Envoy-style ejection with panic cap).
#derive(Eq, Debug)
pub(all) struct OutlierConfig {
  consecutive_errors : Int32
  base_eject : @moondate.Span
  max_eject_percent : Int32
  success_rate_stdev : Double
  min_hosts : Int32
  min_requests : Int64
  interval : @moondate.Span
}

///|
pub extend OutlierConfig with Debug::{to_repr}

///|
pub extend OutlierConfig with Eq::{not_equal, equal}

///|
/// Preset configuration: 5 consecutive errors, 30s base ejection, 50% panic cap.
pub let outlier_config : OutlierConfig = {
  consecutive_errors: 5,
  base_eject: @moondate.Span::new(seconds=30L),
  max_eject_percent: 50,
  success_rate_stdev: 1.9,
  min_hosts: 3,
  min_requests: 10L,
  interval: @moondate.Span::new(seconds=10L),
}

///|
pub fn OutlierConfig::new(
  consecutive_errors~ : Int32 = outlier_config.consecutive_errors,
  base_eject~ : @moondate.Span = outlier_config.base_eject,
  max_eject_percent~ : Int32 = outlier_config.max_eject_percent,
  success_rate_stdev~ : Double = outlier_config.success_rate_stdev,
  min_hosts~ : Int32 = outlier_config.min_hosts,
  min_requests~ : Int64 = outlier_config.min_requests,
  interval~ : @moondate.Span = outlier_config.interval,
) -> OutlierConfig {
  {
    consecutive_errors,
    base_eject,
    max_eject_percent,
    success_rate_stdev,
    min_hosts,
    min_requests,
    interval,
  }
}

///|
/// Resolve a base `OutlierConfig` against flat overrides using `@moonknob` precedence.
#callsite(autofill(loc))
pub fn OutlierConfig::resolve(
  config~ : OutlierConfig = outlier_config,
  consecutive_errors? : Int32,
  base_eject? : @moondate.Span,
  max_eject_percent? : Int32,
  success_rate_stdev? : Double,
  min_hosts? : Int32,
  min_requests? : Int64,
  interval? : @moondate.Span,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[OutlierConfig] = Ignore,
  loc~ : SourceLoc,
) -> OutlierConfig {
  let names : Array[String] = []
  let pick = fn(name : String) -> Bool {
    names.push(name)
    match wins {
      Extra => true
      Base => false
    }
  }
  let merged : OutlierConfig = {
    consecutive_errors: match consecutive_errors {
      Some(v) if pick("consecutive_errors") => v
      _ => config.consecutive_errors
    },
    base_eject: match base_eject {
      Some(v) if pick("base_eject") => v
      _ => config.base_eject
    },
    max_eject_percent: match max_eject_percent {
      Some(v) if pick("max_eject_percent") => v
      _ => config.max_eject_percent
    },
    success_rate_stdev: match success_rate_stdev {
      Some(v) if pick("success_rate_stdev") => v
      _ => config.success_rate_stdev
    },
    min_hosts: match min_hosts {
      Some(v) if pick("min_hosts") => v
      _ => config.min_hosts
    },
    min_requests: match min_requests {
      Some(v) if pick("min_requests") => v
      _ => config.min_requests
    },
    interval: match interval {
      Some(v) if pick("interval") => v
      _ => config.interval
    },
  }
  clash.settle(
    config,
    merged,
    names,
    "OutlierConfig::resolve: config and arguments",
    loc~,
  )
}

///|
/// Per-host outlier detector backed by `@moonward.Window[@moonward.Tally]`.
///
/// Combines consecutive `Broken` error ejection with cluster-wide Z-score
/// success-rate outlier ejection, progressive `base_eject * eject_count` backoff,
/// automatic recovery on expiry, and a strict `max_eject_percent` panic cap.
struct OutlierDetector {
  config : OutlierConfig
  windows : Array[@moonward.Window[@moonward.Tally]]
  consecutive : Array[Int32]
  eject_counts : Array[Int32]
  eject_until : Array[Int64]
  ejected : Array[Bool]
}

///|
pub fn OutlierDetector::new(
  host_count : Int32,
  config~ : OutlierConfig = outlier_config,
  now~ : Int64 = 0L,
) -> OutlierDetector {
  let n = if host_count > 0 { host_count } else { 0 }
  let win_span = if config.interval.nanos > 0L {
    config.interval
  } else {
    @moondate.Span::new(seconds=10L)
  }
  let windows : Array[@moonward.Window[@moonward.Tally]] = []
  let consecutive : Array[Int32] = []
  let eject_counts : Array[Int32] = []
  let eject_until : Array[Int64] = []
  let ejected : Array[Bool] = []
  for i = 0; i < n; i = i + 1 {
    windows.push(@moonward.Window::new(size=10, window=win_span, now~))
    consecutive.push(0)
    eject_counts.push(0)
    eject_until.push(0L)
    ejected.push(false)
  }
  { config, windows, consecutive, eject_counts, eject_until, ejected, }
}

///|
pub fn OutlierDetector::host_count(self : OutlierDetector) -> Int32 {
  self.ejected.length()
}

///|
/// Maximum number of hosts allowed to be ejected simultaneously under the
/// panic protection threshold.
pub fn OutlierDetector::max_ejectable(self : OutlierDetector) -> Int32 {
  let pct = if self.config.max_eject_percent < 0 {
    0
  } else if self.config.max_eject_percent > 100 {
    100
  } else {
    self.config.max_eject_percent
  }
  self.ejected.length() * pct / 100
}

///|
fn OutlierDetector::refresh(self : OutlierDetector, now : Int64) -> Unit {
  for i = 0; i < self.ejected.length(); i = i + 1 {
    if self.ejected[i] && now >= self.eject_until[i] {
      self.ejected[i] = false
      self.consecutive[i] = 0
    }
  }
}

///|
pub fn OutlierDetector::ejected_count(
  self : OutlierDetector,
  now : Int64,
) -> Int32 {
  self.refresh(now)
  let mut count = 0
  for flag in self.ejected {
    if flag {
      count += 1
    }
  }
  count
}

///|
pub fn OutlierDetector::is_ejected(
  self : OutlierDetector,
  host : Int32,
  now : Int64,
) -> Bool {
  if host < 0 || host >= self.ejected.length() {
    return false
  }
  self.refresh(now)
  self.ejected[host]
}

///|
pub fn OutlierDetector::eject_count(
  self : OutlierDetector,
  host : Int32,
) -> Int32 {
  if host >= 0 && host < self.eject_counts.length() {
    self.eject_counts[host]
  } else {
    0
  }
}

///|
pub fn OutlierDetector::uneject(self : OutlierDetector, host : Int32) -> Unit {
  if host >= 0 && host < self.ejected.length() {
    self.ejected[host] = false
    self.consecutive[host] = 0
    self.eject_until[host] = 0L
  }
}

///|
fn OutlierDetector::try_eject(
  self : OutlierDetector,
  host : Int32,
  now : Int64,
) -> Bool {
  if self.ejected[host] {
    return false
  }
  let mut cur = 0
  for flag in self.ejected {
    if flag {
      cur += 1
    }
  }
  if cur >= self.max_ejectable() {
    return false
  }
  self.eject_counts[host] += 1
  let mult = self.eject_counts[host].to_int64()
  self.ejected[host] = true
  self.eject_until[host] = now + self.config.base_eject.nanos * mult
  self.consecutive[host] = 0
  true
}

///|
/// Record a request outcome for `host` at `now`. Triggers consecutive-error
/// ejection immediately if the threshold and panic cap allow.
pub fn OutlierDetector::record(
  self : OutlierDetector,
  host : Int32,
  ok : Bool,
  now : Int64,
) -> Bool {
  if host < 0 || host >= self.ejected.length() {
    return false
  }
  self.refresh(now)
  let bucket = self.windows[host].slot(now)
  if ok {
    bucket.add(@moonward.Success)
    self.consecutive[host] = 0
    return false
  }
  bucket.add(@moonward.Failure)
  self.consecutive[host] += 1
  if self.config.consecutive_errors > 0 &&
    self.consecutive[host] >= self.config.consecutive_errors {
    return self.try_eject(host, now)
  }
  false
}

///|
/// Record an `@moonward.ErrorClass` outcome: only `Broken` counts as a failure.
pub fn OutlierDetector::record_class(
  self : OutlierDetector,
  host : Int32,
  cls : @moonward.ErrorClass,
  now : Int64,
) -> Bool {
  match cls {
    @moonward.Broken => self.record(host, false, now)
    @moonward.Refused | @moonward.Exceeded => self.record(host, true, now)
  }
}

///|
/// Evaluate cluster-wide success rates and eject statistical outliers whose
/// success rate falls below `mean - success_rate_stdev * stdev`, respecting
/// `min_hosts`, `min_requests`, and `max_eject_percent`.
pub fn OutlierDetector::evaluate(
  self : OutlierDetector,
  now : Int64,
) -> Array[Int32] {
  self.refresh(now)
  let newly : Array[Int32] = []
  let rates : Array[(Int32, Double)] = []
  for i = 0; i < self.windows.length(); i = i + 1 {
    if self.ejected[i] {
      continue
    }
    let mut total = 0L
    let mut ok = 0L
    self.windows[i].each(
      now,
      fn(b) {
        total += b.total
        ok += b.success
      },
      current=true,
    )
    if total >= self.config.min_requests {
      rates.push((i, ok.to_double() / total.to_double()))
    }
  }
  if rates.length() < self.config.min_hosts {
    return newly
  }
  let mut sum = 0.0
  for pair in rates {
    sum += pair.1
  }
  let mean = sum / rates.length().to_double()
  let mut sq = 0.0
  for pair in rates {
    let diff = pair.1 - mean
    sq += diff * diff
  }
  let stdev = (sq / rates.length().to_double()).sqrt()
  let threshold = mean - self.config.success_rate_stdev * stdev
  for pair in rates {
    if pair.1 < threshold && self.try_eject(pair.0, now) {
      newly.push(pair.0)
    }
  }
  newly
}
