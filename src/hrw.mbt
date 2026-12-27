// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Weighted Highest Random Weight (Rendezvous) consistent hash with optional
/// `(1 + epsilon)` bounded-load capacity capping.
///
/// Hot keys skip any bucket whose current load would exceed
/// `ceil(load_factor * total_load * node_weight / total_weight)` and spill over
/// to the next highest-scoring node.
struct Rendezvous {
  names : Array[String]
  weights : Array[Double]
  load_factor : Double
}

///|
pub fn Rendezvous::new(
  weights~ : Array[(String, Double)] = [],
  load_factor~ : Double = 1.25,
) -> Rendezvous {
  let lf = if load_factor < 1.0 { 1.0 } else { load_factor }
  let r : Rendezvous = { names: [], weights: [], load_factor: lf, }
  for entry in weights {
    r.add(entry.0, weight=entry.1)
  }
  r
}

///|
/// Add or update a node with the given positive weight.
pub fn Rendezvous::add(
  self : Rendezvous,
  name : String,
  weight~ : Double = 1.0,
) -> Unit {
  if weight <= 0.0 {
    return
  }
  for i = 0; i < self.names.length(); i = i + 1 {
    if self.names[i] == name {
      self.weights[i] = weight
      return
    }
  }
  self.names.push(name)
  self.weights.push(weight)
}

///|
/// Remove a node by name. Returns `true` if the node was present.
pub fn Rendezvous::remove(self : Rendezvous, name : String) -> Bool {
  for i = 0; i < self.names.length(); i = i + 1 {
    if self.names[i] == name {
      self.names.remove(i) |> ignore
      self.weights.remove(i) |> ignore
      return true
    }
  }
  false
}

///|
pub fn Rendezvous::len(self : Rendezvous) -> Int32 {
  self.names.length()
}

///|
pub fn Rendezvous::name_at(self : Rendezvous, index : Int32) -> String? {
  if index >= 0 && index < self.names.length() {
    Some(self.names[index])
  } else {
    None
  }
}

///|
fn hrw_score(key : UInt64, name : String, weight : Double) -> Double {
  let h = splitmix64(fnv64(name, key ^ 0x9e3779b97f4a7c15UL))
  let u = ((h >> 11).to_double() + 1.0) / 9007199254740993.0
  let log_u = -@math.ln(u)
  if log_u <= 0.0 {
    0.0
  } else {
    weight / log_u
  }
}

///|
/// Unbounded weighted HRW pick returning node index in `[0, len)`, or `-1`.
pub fn Rendezvous::pick(self : Rendezvous, key : UInt64) -> Int32 {
  let n = self.names.length()
  if n == 0 {
    return -1
  }
  let mut best = 0
  let mut best_score = hrw_score(key, self.names[0], self.weights[0])
  for i = 1; i < n; i = i + 1 {
    let s = hrw_score(key, self.names[i], self.weights[i])
    if s > best_score {
      best = i
      best_score = s
    }
  }
  best
}

///|
/// Bounded-load weighted HRW pick.
///
/// Given current active load counts in `loads`, skips any node whose load has
/// reached its proportional cap `ceil(load_factor * (sum(loads) + 1) * w_i / W)`.
/// Falls back to the highest-scoring node if all buckets are at capacity.
pub fn Rendezvous::pick_bounded(
  self : Rendezvous,
  key : UInt64,
  loads : ArrayView[Int32],
) -> Int32 {
  let n = self.names.length()
  if n == 0 {
    return -1
  }
  let mut total_load = 1.0
  let mut total_weight = 0.0
  for i = 0; i < n; i = i + 1 {
    if i < loads.length() && loads[i] > 0 {
      total_load += loads[i].to_double()
    }
    total_weight += self.weights[i]
  }
  if total_weight <= 0.0 {
    return -1
  }
  let mut best_any = -1
  let mut best_any_score = -1.0
  let mut best_ok = -1
  let mut best_ok_score = -1.0
  for i = 0; i < n; i = i + 1 {
    let s = hrw_score(key, self.names[i], self.weights[i])
    if best_any < 0 || s > best_any_score {
      best_any = i
      best_any_score = s
    }
    let cap = @math.ceil(
      self.load_factor * total_load * (self.weights[i] / total_weight),
    ).to_int()
    let cur = if i < loads.length() { loads[i] } else { 0 }
    if cur < cap && (best_ok < 0 || s > best_ok_score) {
      best_ok = i
      best_ok_score = s
    }
  }
  if best_ok >= 0 {
    best_ok
  } else {
    best_any
  }
}

///|
pub impl Balancer for Rendezvous with fn pick_node(
  self,
  count : Int32,
  key~ : UInt64,
  now~ : Int64,
  roll~ : Double,
) -> Int32 {
  ignore(now)
  ignore(roll)
  if count <= 0 {
    return -1
  }
  let idx = self.pick(key)
  if idx >= 0 && idx < count {
    idx
  } else {
    jump_hash(key, count)
  }
}
