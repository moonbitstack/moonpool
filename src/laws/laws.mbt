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
