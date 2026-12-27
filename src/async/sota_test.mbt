// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
struct MockConn {
  id : Int32
  mut dirty : Bool
}

///|
impl @moonpool.Lifecycle for MockConn with fn create() {
  { id: 1, dirty: false, }
}

///|
impl @moonpool.Lifecycle for MockConn with fn recycle(self) {
  self.dirty = false
  true
}

///|
async test "async pool config resolve, recycle, and lifecycle" {
  let cfg = @async.AsyncPoolConfig::resolve(
    config=@async.async_pool_config,
    limits=@moonpool.Limits::new(size=2, idle=2, min_idle=1),
    max_waiters=1,
    fairness=Lifo,
  )
  assert_eq(cfg.max_waiters, 1)
  assert_eq(cfg.fairness, Lifo)
  let pool : @async.AsyncPool[MockConn] = @async.AsyncPool::from_lifecycle(
    config=cfg,
  )
  let c = pool.acquire()
  assert_eq(c.id, 1)
  c.dirty = true
  pool.release(c)
  let c2 = pool.acquire()
  assert_false(c2.dirty)
  pool.release(c2)
  @sync.AsyncClosable::close_async(pool)
  assert_true(pool.is_closed())
}

///|
async test "pool maintainer warms up to min_idle and evicts stale" {
  let next_id : Ref[Int32] = { val: 0, }
  let clock : Ref[Int64] = { val: 0L, }
  let pool : @async.AsyncPool[Ref[Int32]] = @async.AsyncPool::new(
    fn() {
      next_id.val += 1
      { val: next_id.val, }
    },
    limits=@moonpool.Limits::new(
      size=4,
      idle=4,
      min_idle=3,
      keep=@moondate.Span::new(seconds=10L),
    ),
    now=() => clock.val,
  )
  let maintainer = @async.PoolMaintainer::new(
    pool,
    config=@async.maintain_config,
  )
  let report = maintainer.tick()
  assert_eq(report.warmed, 3)
  assert_eq(pool.idle(), 3)
  clock.val = 15_000_000_000L
  let report2 = maintainer.tick()
  assert_eq(report2.evicted, 3)
  assert_eq(report2.warmed, 3)
  assert_eq(pool.idle(), 3)
  pool.close()
}

///|
suberror Fault {
  Down
}

///|
async test "cluster pool fails over on broken error" {
  let make_pool = fn(tag : Int32) -> @async.AsyncPool[Ref[Int32]] {
    @async.AsyncPool::new(fn() { { val: tag, } }, classify=fn(_e) {
      @moonward.Broken
    })
  }
  let pools = [make_pool(10), make_pool(20)]
  let bal : &@moonpool.Balancer = @moonpool.RoundRobin::new()
  let cluster : @async.ClusterPool[String, Ref[Int32]] = @async.ClusterPool::new(
    pools,
    bal,
    max_retries=2,
  )
  let result = cluster.with_key("user-1", item => {
    if item.val == 10 {
      raise Down
    }
    item.val
  })
  assert_eq(result, 20)
  cluster.close()
}
