// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "pool law invariants" {
  assert_eq(@laws.pool_live_invariant(10, 3, 4), 7)
  assert_eq(@laws.pool_acquire_invariant(10, 3, 4), 8)
  assert_eq(@laws.pool_release_invariant(3, 4), 7)
}
