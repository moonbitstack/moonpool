// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
pub fn pool_live_invariant(
  size : Int32,
  idle : Int32,
  busy : Int32,
) -> Int32 where {
  proof_require: size >= 0 && idle >= 0 && busy >= 0 && idle + busy <= size,
  proof_ensure: result => result == idle + busy && result <= size,
} {
  idle + busy
}

///|
pub fn pool_acquire_invariant(
  size : Int32,
  idle : Int32,
  busy : Int32,
) -> Int32 where {
  proof_require: size >= 0 && idle >= 0 && busy >= 0 && idle + busy < size,
  proof_ensure: result => result == idle + busy + 1 && result <= size,
} {
  idle + busy + 1
}

///|
pub fn pool_release_invariant(
  idle : Int32,
  busy : Int32,
) -> Int32 where {
  proof_require: busy >= 1 && idle >= 0,
  proof_ensure: result => result == idle + busy,
} {
  idle + 1 + (busy - 1)
}

///|
pub fn pool_stale_invariant(
  size : Int32,
  idle : Int32,
  busy : Int32,
) -> Int32 where {
  proof_require: size >= 0 && idle >= 1 && busy >= 0 && idle + busy <= size,
  proof_ensure: result => {
    result >= 0 && result == idle - 1 + busy && result < size
  },
} {
  idle - 1 + busy
}

///|
pub fn pool_unmade_invariant(
  size : Int32,
  idle : Int32,
  busy : Int32,
) -> Int32 where {
  proof_require: size >= 0 && idle >= 0 && busy >= 1 && idle + busy <= size,
  proof_ensure: result => {
    result >= 0 && result == idle + busy - 1 && result < size
  },
} {
  idle + (busy - 1)
}

///|
pub fn pool_min_idle_deficit(
  size : Int32,
  min_idle : Int32,
  live : Int32,
) -> Int32 where {
  proof_require: size >= 0 &&
  min_idle >= 0 &&
  min_idle <= size &&
  live >= 0 &&
  live <= size,
  proof_ensure: result => {
    result >= 0 && live + result <= size && (live < min_idle || result == 0)
  },
} {
  if min_idle > live {
    min_idle - live
  } else {
    0
  }
}

///|
pub fn weighted_zero_sum_step(
  c0 : Int32,
  c1 : Int32,
  c2 : Int32,
  w0 : Int32,
  w1 : Int32,
  w2 : Int32,
) -> Int32 where {
  proof_require: c0 + c1 + c2 == 0 &&
  w0 > 0 &&
  w1 > 0 &&
  w2 > 0 &&
  w0 + w1 + w2 <= 10000 &&
  c0 >= -10000 &&
  c0 <= 10000 &&
  c1 >= -10000 &&
  c1 <= 10000 &&
  c2 >= -10000 &&
  c2 <= 10000,
  proof_ensure: result => result == 0,
} {
  let s0 = c0 + w0
  let s1 = c1 + w1
  let s2 = c2 + w2
  let total = w0 + w1 + w2
  let (n0, n1, n2) = if s0 >= s1 && s0 >= s2 {
    (s0 - total, s1, s2)
  } else if s1 >= s2 {
    (s0, s1 - total, s2)
  } else {
    (s0, s1, s2 - total)
  }
  n0 + n1 + n2
}

///|
pub fn jump_hash_bounds(
  b : Int32,
  n : Int32,
) -> Int32 where {
  proof_require: n > 0 && b >= 0 && b < n,
  proof_ensure: result => result >= 0 && result < n,
} {
  b
}

///|
pub fn life_jitter_positive(
  life : Int64,
  jitter_pct : Int64,
  roll_pct : Int64,
) -> Int64 where {
  proof_require: life >= 10000L &&
  life <= 1000000000000L &&
  jitter_pct >= 0L &&
  jitter_pct <= 50L &&
  roll_pct >= 0L &&
  roll_pct <= 100L,
  proof_ensure: result => result > 0L && result <= life,
} {
  let scale = 10000L - jitter_pct * (100L - roll_pct)
  life * scale / 10000L
}

///|
pub fn outlier_panic_cap(
  hosts : Int32,
  max_pct : Int32,
  ejected : Int32,
) -> Bool where {
  proof_require: hosts >= 0 &&
  hosts <= 10000 &&
  max_pct >= 0 &&
  max_pct <= 100 &&
  ejected >= 0,
  proof_ensure: result => {
    hosts * max_pct / 100 >= 0 &&
    hosts * max_pct / 100 <= hosts &&
    (!result || ejected + 1 <= hosts * max_pct / 100)
  },
} {
  let cap = hosts * max_pct / 100
  ejected < cap
}
