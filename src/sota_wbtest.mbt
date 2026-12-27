// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "limits life_jitter spreads expiry uniformly and min_idle deficit works" {
  let lim = Limits::new(
    size=4,
    idle=4,
    min_idle=3,
    keep=forever,
    life=@moondate.Span::new(seconds=100L),
    life_jitter=0.2,
  )
  assert_eq(lim.effective_life(0.0), 80_000_000_000L)
  assert_eq(lim.effective_life(0.5), 90_000_000_000L)
  assert_eq(lim.effective_life(1.0), 100_000_000_000L)
  let pool : Pool[Ref[Int32]] = Pool::new(limits=lim)
  assert_eq(pool.deficit(), 3)
  let a : Ref[Int32] = { val: 1, }
  let b : Ref[Int32] = { val: 2, }
  assert_true(pool.take(0L, roll=0.0) is Make)
  pool.made(a, 0L)
  assert_eq(pool.deficit(), 2)
  assert_true(pool.take(0L, roll=1.0) is Make)
  pool.made(b, 0L)
  assert_eq(pool.deficit(), 1)
  assert_true(pool.give(a, 1_000L))
  assert_true(pool.give(b, 1_000L))
  let evicted = pool.evict(85_000_000_000L)
  assert_eq(evicted.length(), 1)
  assert_true(physical_equal(evicted[0], a))
  assert_eq(pool.idle(), 1)
}

///|
test "peak_ewma avoids slow and failing nodes" {
  let cfg = EwmaConfig::resolve(
    config=ewma_config,
    decay=@moondate.Span::new(seconds=5L),
    penalty=@moondate.Span::new(millis=100L),
    default_rtt=@moondate.Span::new(millis=1L),
  )
  let bal = PeakEwma::new(4, config=cfg, now=0L)
  for i = 0; i < 4; i = i + 1 {
    bal.release(i, 1_000_000L, true, 1_000_000L)
  }
  bal.release(0, 50_000_000L, true, 2_000_000L)
  assert_true(bal.ewma_of(0) > bal.ewma_of(1) * 10.0)
  let chosen = bal.pick(4, 3_000_000L, first=0.01, second=0.3)
  assert_eq(chosen, 1)
  bal.release(2, 1_000_000L, false, 4_000_000L)
  assert_true(bal.ewma_of(2) >= 100_000_000.0)
}

///|
test "jump_hash matches reference vectors and bounds" {
  assert_eq(jump_hash(0UL, 0), -1)
  assert_eq(jump_hash(0UL, 1), 0)
  assert_eq(jump_hash(42UL, 1), 0)
  // Standard Lamping-Veach 2014 reference outputs
  assert_eq(jump_hash(1UL, 10), 6)
  assert_eq(jump_hash(2UL, 10), 6)
  assert_eq(jump_hash(3UL, 10), 8)
  assert_eq(jump_hash(123456789UL, 100), 34)
  assert_eq(jump_hash(999UL, 64), 59)
  for k = 0UL; k < 200UL; k = k + 1UL {
    let b = jump_hash(k, 17)
    assert_true(b >= 0 && b < 17)
  }
}

///|
test "maglev builds full prime table with minimal disruption" {
  let nodes = ["n0", "n1", "n2", "n3", "n4"]
  let m = Maglev::new(nodes)
  assert_eq(m.len(), 5)
  assert_eq(m.table_len(), 65537)
  let idx = m.lookup(987654321UL)
  assert_true(idx >= 0 && idx < 5)
  assert_eq(m.lookup(987654321UL), idx)
  assert_true(m.lookup_name(987654321UL) is Some(_))
  let m2 = Maglev::new(["n0", "n1", "n2", "n3"])
  let mut moved = 0
  for k = 0UL; k < 1000UL; k = k + 1UL {
    if m.lookup_name(k) != m2.lookup_name(k) {
      moved += 1
    }
  }
  assert_true(moved > 100 && moved < 350)
}

///|
test "rendezvous bounded load caps hot keys" {
  let r = Rendezvous::new(
    weights=[("a", 1.0), ("b", 1.0), ("c", 1.0), ("d", 1.0)],
    load_factor=1.25,
  )
  assert_eq(r.len(), 4)
  let loads : Array[Int32] = [0, 0, 0, 0]
  for i = 0; i < 400; i = i + 1 {
    let hot_key = if i % 2 == 0 { 7UL } else { i.to_uint64() }
    let idx = r.pick_bounded(hot_key, loads)
    assert_true(idx >= 0 && idx < 4)
    loads[idx] += 1
  }
  let mut max_load = 0
  for l in loads {
    if l > max_load {
      max_load = l
    }
  }
  assert_true(max_load <= 126)
}

///|
test "outlier detector ejects broken and statistical outliers with panic cap" {
  let cfg = OutlierConfig::resolve(
    config=outlier_config,
    consecutive_errors=3,
    base_eject=@moondate.Span::new(seconds=10L),
    max_eject_percent=50,
    min_hosts=3,
    min_requests=5L,
  )
  let det = OutlierDetector::new(4, config=cfg, now=0L)
  assert_eq(det.max_ejectable(), 2)
  assert_false(det.record_class(0, @moonward.Broken, 1L))
  assert_false(det.record_class(0, @moonward.Refused, 2L))
  assert_false(det.record_class(0, @moonward.Broken, 3L))
  assert_false(det.record_class(0, @moonward.Broken, 4L))
  assert_true(det.record_class(0, @moonward.Broken, 5L))
  assert_true(det.is_ejected(0, 6L))
  assert_eq(det.eject_count(0), 1)
  // Auto-recovery after 10s
  assert_false(det.is_ejected(0, 10_000_000_010L))
  // Panic cap prevents ejecting > 2 of 4 hosts
  for h = 1; h < 4; h = h + 1 {
    ignore(det.record(h, false, 10_000_000_011L))
    ignore(det.record(h, false, 10_000_000_012L))
    ignore(det.record(h, false, 10_000_000_013L))
  }
  assert_eq(det.ejected_count(10_000_000_014L), 2)
}

///|
test "balancer trait accepts built-in strategies" {
  let rr : &Balancer = RoundRobin::new()
  assert_eq(rr.pick_node(3, key=0UL, now=0L, roll=0.0), 0)
  assert_eq(rr.pick_node(3, key=0UL, now=0L, roll=0.0), 1)
  let mg : &Balancer = Maglev::new(["a", "b", "c"], table_size=101)
  let p = mg.pick_node(3, key=55UL, now=0L, roll=0.0)
  assert_true(p >= 0 && p < 3)
}
