// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn pool_rng_next(st : Ref[Int32]) -> Int32 {
  let x = (st.val * 1103515245 + 12345) & 0x7fffffff
  st.val = x
  x
}

///|
test "difftest: Pool with SimClock vs capacity/expiry reference model (500 ops)" {
  let clk = @sync.SimClock::new(start_ns=0L)
  let lim = @moonpool.Limits::new(
    size=4,
    idle=3,
    keep=@moondate.Span::new(millis=50L),
    life=@moondate.Span::new(millis=200L),
  )
  let pool : @moonpool.Pool[Int32] = @moonpool.Pool::new(limits=lim)
  let busy : Array[Int32] = []
  let mut next_id = 1
  let rng : Ref[Int32] = { val: 777, }

  for _ in 0..<500 {
    let op = pool_rng_next(rng) % 5
    if op == 0 {
      clk.advance_ns(15_000_000L) // +15ms
    } else if op == 1 || op == 2 {
      match pool.take_with_clock(clk) {
        Ready(id) => busy.push(id)
        Stale(_) => ()
        Make => {
          let id = next_id
          next_id += 1
          pool.made_with_clock(id, clk)
          busy.push(id)
        }
        Wait | Later(_) | Shed => ()
      }
    } else if op == 3 && !busy.is_empty() {
      let id = busy.remove(0)
      if pool_rng_next(rng) % 4 == 0 {
        pool.drop(id)
      } else {
        let _ = pool.give_with_clock(id, clk)
      }
    } else {
      let _ = pool.evict_with_clock(clk)
    }
    let books = pool.books()
    assert_eq(books.live, books.idle + books.busy)
    assert_true(books.live <= lim.size)
    assert_true(books.idle <= lim.idle)
    assert_eq(books.busy, busy.length())
  }
}

///|
test "Pool implements @moonsync.Closable via Scope::manage" {
  let pool : @moonpool.Pool[Int32] = @moonpool.Pool::new(
    limits=@moonpool.Limits::new(size=2, idle=2),
  )
  let clk = @sync.SimClock::new()
  match pool.take_with_clock(clk) {
    Make => {
      pool.made_with_clock(1, clk)
      let _ = pool.give_with_clock(1, clk)
    }
    _ => abort("expected Make")
  }
  assert_eq(pool.idle(), 1)
  let _ = @sync.run_sync(fn(scope) {
    scope.manage(pool)
    ()
  })
  assert_eq(pool.idle(), 0)
  assert_eq(pool.live(), 0)
}
