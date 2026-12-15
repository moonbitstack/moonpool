// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "bench Pool take+give steady state 1000" (b : @bench.T) {
  let pool : @moonpool.Pool[Int32] = @moonpool.Pool::new(
    limits=@moonpool.Limits::new(size=4, idle=4),
  )
  match pool.take(0L) {
    Make => {
      pool.made(1, 0L)
      let _ = pool.give(1, 0L)
    }
    _ => ()
  }
  b.bench(fn() {
    let mut hits = 0
    for i in 0..<1000 {
      let ts = i.to_int64() * 1000L
      match pool.take(ts) {
        Ready(v) => {
          hits += v
          let _ = pool.give(v, ts)
        }
        _ => ()
      }
    }
    b.keep(hits)
  })
}

///|
test "bench Pool evict 128 idle items" (b : @bench.T) {
  let lim = @moonpool.Limits::new(
    size=128,
    idle=128,
    keep=@moondate.Span::new(millis=10L),
  )
  b.bench(fn() {
    let pool : @moonpool.Pool[Int32] = @moonpool.Pool::new(limits=lim)
    for i in 0..<128 {
      match pool.take(0L) {
        Make => {
          pool.made(i, 0L)
          let _ = pool.give(i, 0L)
        }
        _ => ()
      }
    }
    b.keep(pool.evict(20_000_000L).length())
  })
}

///|
test "bench pick power-of-two-choices 1000" (b : @bench.T) {
  let pools : Array[@moonpool.Pool[Int32]] = Array::makei(4, fn(_) {
    @moonpool.Pool::new()
  })
  b.bench(fn() {
    let mut idx = 0
    for i in 0..<1000 {
      let r = (i % 10).to_double() / 10.0
      idx += @moonpool.pick(pools[:], 0L, first=r, second=0.5)
    }
    b.keep(idx)
  })
}
