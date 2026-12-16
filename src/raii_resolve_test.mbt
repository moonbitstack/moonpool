// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv suberror LeaseBoom

///|
test "Limits::resolve and Ward::resolve honor @moonknob precedence" {
  let l1 = @moonpool.Limits::resolve(size=32, idle=8)
  assert_eq(l1.size, 32)
  assert_eq(l1.idle, 8)
  let l2 = @moonpool.Limits::resolve(config=l1, size=64, wins=Base)
  assert_eq(l2.size, 32)

  let w1 = @moonpool.Ward::resolve(backoff=@moonpool.backoff)
  assert_true(w1.backoff is Some(_))
  let w2 = @moonpool.Ward::resolve(
    config=w1,
    backoff=@moonpool.Backoff::new(attempts=9),
    wins=Base,
  )
  assert_eq(w2.backoff.unwrap().attempts, 3)
}

///|
test "Pool::with_lease returns item via defer on normal and raised paths" {
  let p : @moonpool.Pool[Int32] = @moonpool.Pool::new(
    limits=@moonpool.Limits::new(size=2),
  )
  let mut next_id = 1
  let r1 = p.with_lease(
    0L,
    fn() {
      let id = next_id
      next_id += 1
      id
    },
    fn(conn) { conn * 10 },
  )
  assert_eq(r1, Some(10))
  assert_eq(p.idle(), 1)
  assert_eq(p.busy(), 0)

  let r2 : Int32? = p.with_lease(1L, fn() { 99 }, fn(_conn) -> Int32 raise {
    raise LeaseBoom
  }) catch {
    LeaseBoom => None
    _ => abort("unexpected error")
  }
  assert_eq(r2, None)
  assert_eq(p.idle(), 1)
  assert_eq(p.busy(), 0)
}
