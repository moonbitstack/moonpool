// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv struct FakeConn {
  id : Int32
  mut healthy : Bool
}

///|
priv suberror AppOpErr {
  InvalidQuery
  IoFailure
}

///|
async test "AsyncPool borrows, reuses, and destroys on close" {
  let mut next_id = 0
  let destroyed : Array[Int32] = []
  let mut clock = 0L
  let pool : @async.AsyncPool[FakeConn] = @async.AsyncPool::new(
    () => {
      next_id += 1
      { id: next_id, healthy: true, }
    },
    destroy=c => destroyed.push(c.id),
    limits=@moonpool.Limits::new(size=2, idle=2),
    now=() => clock,
  )
  let c1 = pool.acquire()
  assert_eq(c1.id, 1)
  pool.release(c1)
  assert_eq(pool.idle(), 1)
  let c2 = pool.acquire()
  assert_eq(c2.id, 1)
  pool.release(c2)
  clock = 100L
  pool.close()
  assert_eq(pool.is_closed(), true)
  assert_eq(destroyed, [1])
}

///|
async test "AsyncPool wakes FIFO waiter when busy resource is released" {
  let mut next_id = 0
  let pool : @async.AsyncPool[FakeConn] = @async.AsyncPool::new(
    () => {
      next_id += 1
      { id: next_id, healthy: true, }
    },
    limits=@moonpool.Limits::new(size=1, idle=1),
    now=() => 0L,
  )
  let first = pool.acquire()
  assert_eq(first.id, 1)
  let order : Array[String] = []
  @masync.with_task_group(group => {
    let waiter = group.spawn(() => {
      let got = pool.acquire()
      order.push("waiter-got-\{got.id}")
      pool.release(got)
    })
    @masync.pause()
    order.push("holder-releasing")
    pool.release(first)
    waiter.wait()
  })
  assert_eq(order, ["holder-releasing", "waiter-got-1"])
}

///|
async test "AsyncPool health check evicts unhealthy idle resource" {
  let mut next_id = 0
  let destroyed : Array[Int32] = []
  let pool : @async.AsyncPool[FakeConn] = @async.AsyncPool::new(
    () => {
      next_id += 1
      { id: next_id, healthy: true, }
    },
    destroy=c => destroyed.push(c.id),
    health=c => c.healthy,
    limits=@moonpool.Limits::new(size=2, idle=2),
    now=() => 0L,
  )
  let c1 = pool.acquire()
  c1.healthy = false
  pool.release(c1)
  let c2 = pool.acquire()
  assert_eq(c2.id, 2)
  assert_eq(destroyed, [1])
  pool.release(c2)
  pool.close()
}

///|
async test "with_resource keeps Refused item and discards Broken item" {
  let mut next_id = 0
  let destroyed : Array[Int32] = []
  let pool : @async.AsyncPool[FakeConn] = @async.AsyncPool::new(
    () => {
      next_id += 1
      { id: next_id, healthy: true, }
    },
    destroy=c => destroyed.push(c.id),
    classify=e => {
      match e {
        InvalidQuery => @moonward.Refused
        _ => @moonward.Broken
      }
    },
    limits=@moonpool.Limits::new(size=2, idle=2),
    now=() => 0L,
  )
  let r1 : Result[Unit, Error] = Ok(
    pool.with_resource(_c => raise InvalidQuery),
  ) catch {
    e => Err(e)
  }
  assert_eq(r1 is Err(_), true)
  assert_eq(pool.idle(), 1)
  assert_eq(destroyed, [])

  let r2 : Result[Unit, Error] = Ok(pool.with_resource(_c => raise IoFailure)) catch {
    e => Err(e)
  }
  assert_eq(r2 is Err(_), true)
  assert_eq(pool.idle(), 0)
  assert_eq(pool.live(), 0)
  assert_eq(destroyed, [1])
}

///|
async test "AsyncPool sleeps on Later, raises Shed, and wakes on close" {
  let sleeps : Array[Int64] = []
  let mut attempts = 0
  let mut clock = 0L
  let bo = @moonward.Backoff::new(
    base=@moondate.Span::new(millis=50L),
    cap=@moondate.Span::new(millis=500L),
    attempts=3,
    jitter=Rigid,
  )
  let ward = @moonpool.Ward::new(backoff=bo)
  let pool : @async.AsyncPool[FakeConn] = @async.AsyncPool::new(
    () => {
      attempts += 1
      if attempts == 1 {
        raise IoFailure
      }
      { id: attempts, healthy: true, }
    },
    limits=@moonpool.Limits::new(size=1, idle=1),
    ward~,
    now=() => clock,
    sleep=ns => {
      sleeps.push(ns)
      clock += ns
    },
  )
  let first : Result[FakeConn, Error] = Ok(pool.acquire()) catch { e => Err(e) }
  assert_eq(first is Err(_), true)
  let c = pool.acquire()
  assert_eq(c.id, 2)
  assert_eq(sleeps.length(), 1)
  pool.release(c)

  // Shedding ward test
  let breaker = @moonward.Breaker::new(sre={ ..@moonward.sre, protection: 0.0, })
  let p_shed : @async.AsyncPool[FakeConn] = @async.AsyncPool::new(
    () => raise IoFailure,
    limits=@moonpool.Limits::new(size=1, idle=1),
    ward=@moonpool.Ward::new(breaker~),
    now=() => 10L,
  )
  let _ = p_shed.acquire() catch { _ => { id: 0, healthy: false, } }
  let res : Result[FakeConn, Error] = Ok(p_shed.acquire()) catch { e => Err(e) }
  assert_eq(res is Err(_), true)

  // Close wakes waiting acquirer with Closed
  let c_hold = pool.acquire()
  let mut got_closed = false
  @masync.with_task_group(group => {
    let w = group.spawn(() => {
      let r : Result[FakeConn, Error] = Ok(pool.acquire()) catch { e => Err(e) }
      match r {
        Err(@async.Closed) => got_closed = true
        _ => ()
      }
    })
    @masync.pause()
    pool.close()
    w.wait()
  })
  assert_eq(got_closed, true)
  pool.release(c_hold)
}
