// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Asynchronous, cooperative resource pool built directly on [`@moonpool.Pool`].
struct AsyncPool[T] {
  pool : @moonpool.Pool[T]
  create : async () -> T
  destroy : (async (T) -> Unit)?
  health : (async (T) -> Bool)?
  recycle : (async (T) -> Bool)?
  classify : (Error) -> @moonward.ErrorClass
  now : () -> Int64
  sleep : async (Int64) -> Unit
  wait_timeout : @moondate.Span?
  max_waiters : Int32
  fairness : QueueFairness
  waiters : WaitRing
  mut active_waiters : Int32
  mut closed : Bool
}

///|
fn default_now() -> Int64 {
  @masync.now() * 1_000_000L
}

///|
async fn default_sleep(ns : Int64) -> Unit {
  let ms = (ns + 999_999L) / 1_000_000L
  if ms > 0L {
    @masync.sleep(ms.to_int())
  } else {
    @masync.pause()
  }
}

///|
fn default_classify(_err : Error) -> @moonward.ErrorClass {
  @moonward.Broken
}

///|
pub fn[T] AsyncPool::new(
  create : async () -> T,
  destroy? : async (T) -> Unit,
  health? : async (T) -> Bool,
  recycle? : async (T) -> Bool,
  classify? : (Error) -> @moonward.ErrorClass,
  limits~ : @moonpool.Limits = @moonpool.limits,
  ward~ : @moonpool.Ward = @moonpool.ward,
  now? : () -> Int64,
  sleep? : async (Int64) -> Unit,
  wait_timeout? : @moondate.Span,
  max_waiters~ : Int32 = 0,
  fairness~ : QueueFairness = Fifo,
) -> AsyncPool[T] {
  {
    pool: @moonpool.Pool::new(limits~, ward~),
    create,
    destroy,
    health,
    recycle,
    classify: classify.unwrap_or(default_classify),
    now: now.unwrap_or(default_now),
    sleep: sleep.unwrap_or(default_sleep),
    wait_timeout,
    max_waiters,
    fairness,
    waiters: WaitRing::new(),
    active_waiters: 0,
    closed: false,
  }
}

///|
pub fn[T, C : @sync.Clock] AsyncPool::from_clock(
  clock : C,
  create : async () -> T,
  destroy? : async (T) -> Unit,
  health? : async (T) -> Bool,
  recycle? : async (T) -> Bool,
  classify? : (Error) -> @moonward.ErrorClass,
  limits~ : @moonpool.Limits = @moonpool.limits,
  ward~ : @moonpool.Ward = @moonpool.ward,
  sleep? : async (Int64) -> Unit,
  wait_timeout? : @moondate.Span,
  max_waiters~ : Int32 = 0,
  fairness~ : QueueFairness = Fifo,
) -> AsyncPool[T] {
  AsyncPool::new(
    create,
    destroy?,
    health?,
    recycle?,
    classify?,
    limits~,
    ward~,
    now=() => clock.now_ns(),
    sleep?,
    wait_timeout?,
    max_waiters~,
    fairness~,
  )
}

///|
pub fn[T] AsyncPool::from_config(
  config : AsyncPoolConfig,
  create : async () -> T,
  destroy? : async (T) -> Unit,
  health? : async (T) -> Bool,
  recycle? : async (T) -> Bool,
  classify? : (Error) -> @moonward.ErrorClass,
  now? : () -> Int64,
  sleep? : async (Int64) -> Unit,
) -> AsyncPool[T] {
  AsyncPool::new(
    create,
    destroy?,
    health?,
    recycle?,
    classify?,
    limits=config.limits,
    ward=config.ward,
    now?,
    sleep?,
    wait_timeout?=config.wait_timeout,
    max_waiters=config.max_waiters,
    fairness=config.fairness,
  )
}

///|
pub fn[T : @moonpool.Lifecycle] AsyncPool::from_lifecycle(
  config~ : AsyncPoolConfig = async_pool_config,
  classify? : (Error) -> @moonward.ErrorClass,
  now? : () -> Int64,
  sleep? : async (Int64) -> Unit,
) -> AsyncPool[T] {
  AsyncPool::from_config(
    config,
    async fn() { T::create() },
    destroy=async fn(item) { item.destroy() },
    health=async fn(item) { item.validate() },
    recycle=async fn(item) { item.recycle() },
    classify?,
    now?,
    sleep?,
  )
}

///|
pub fn[T] AsyncPool::books(self : AsyncPool[T]) -> @moonpool.Books {
  self.pool.books()
}

///|
pub fn[T] AsyncPool::live(self : AsyncPool[T]) -> Int32 {
  self.pool.live()
}

///|
pub fn[T] AsyncPool::idle(self : AsyncPool[T]) -> Int32 {
  self.pool.idle()
}

///|
pub fn[T] AsyncPool::busy(self : AsyncPool[T]) -> Int32 {
  self.pool.busy()
}

///|
pub fn[T] AsyncPool::deficit(self : AsyncPool[T]) -> Int32 {
  self.pool.deficit()
}

///|
pub fn[T] AsyncPool::is_closed(self : AsyncPool[T]) -> Bool {
  self.closed
}

///|
pub fn[T] AsyncPool::pending_waiters(self : AsyncPool[T]) -> Int32 {
  self.active_waiters
}

///|
async fn[T] AsyncPool::destroy_item(self : AsyncPool[T], item : T) -> Unit {
  if self.destroy is Some(drop_fn) {
    drop_fn(item) catch {
      _ => ()
    }
  }
}

///|
fn[T] AsyncPool::wake_one(self : AsyncPool[T]) -> Unit {
  while self.waiters.len > 0 {
    let opt = match self.fairness {
      Fifo => self.waiters.pop_front()
      Lifo => self.waiters.pop_back()
    }
    if opt is Some(w) && !w.cancelled {
      self.active_waiters -= 1
      w.cond.signal()
      return
    }
  }
}

///|
fn[T] AsyncPool::wake_all(self : AsyncPool[T]) -> Unit {
  while self.waiters.len > 0 {
    if self.waiters.pop_front() is Some(w) && !w.cancelled {
      self.active_waiters -= 1
      w.cond.signal()
    }
  }
}

///|
async fn[T] AsyncPool::wait_for_slot(self : AsyncPool[T]) -> Unit {
  if self.max_waiters > 0 && self.active_waiters >= self.max_waiters {
    raise Exhausted
  }
  let waiter : Waiter = { cond: @masync.CondVar::Cond(), cancelled: false, }
  self.waiters.push(waiter)
  self.active_waiters += 1
  match self.wait_timeout {
    Some(span) if span.nanos > 0L => {
      let ms = ((span.nanos + 999_999L) / 1_000_000L).to_int()
      let timeout_ms = if ms > 0 { ms } else { 1 }
      @masync.with_timeout(timeout_ms, async fn() { waiter.cond.wait() }) catch {
        _ => {
          if !waiter.cancelled {
            waiter.cancelled = true
            self.active_waiters -= 1
          }
          raise Timeout
        }
      }
    }
    _ => waiter.cond.wait()
  }
}

///|
pub async fn[T] AsyncPool::acquire(
  self : AsyncPool[T],
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
) -> T {
  while true {
    if self.closed {
      raise Closed
    }
    let ts = (self.now)()
    match self.pool.take(ts, roll~, cpu~) {
      @moonpool.Ready(item) => {
        if self.health is Some(check) {
          let ok = check(item) catch { _ => false }
          if !ok {
            self.pool.drop(item)
            self.destroy_item(item)
            self.wake_one()
            continue
          }
        }
        return item
      }
      @moonpool.Stale(item) => {
        self.destroy_item(item)
        continue
      }
      @moonpool.Make => {
        let res : Result[T, Error] = Ok((self.create)()) catch { e => Err(e) }
        match res {
          Ok(item) => {
            self.pool.made(item, (self.now)())
            return item
          }
          Err(e) => {
            self.pool.unmade((self.now)(), roll~)
            self.wake_one()
            raise e
          }
        }
      }
      @moonpool.Later(span) => (self.sleep)(span.nanos)
      @moonpool.Wait => self.wait_for_slot()
      @moonpool.Shed => raise Shed
    }
  }
  raise Exhausted
}

///|
pub async fn[T] AsyncPool::release(self : AsyncPool[T], item : T) -> Unit {
  if self.closed {
    self.pool.drop(item)
    self.destroy_item(item)
    self.wake_one()
    return
  }
  if self.recycle is Some(reset) {
    let ok = reset(item) catch { _ => false }
    if !ok {
      self.discard(item)
      return
    }
  }
  let kept = self.pool.give(item, (self.now)())
  if !kept {
    self.destroy_item(item)
  }
  self.wake_one()
}

///|
pub async fn[T] AsyncPool::discard(self : AsyncPool[T], item : T) -> Unit {
  self.pool.drop(item)
  self.destroy_item(item)
  self.wake_one()
}

///|
pub async fn[T] AsyncPool::release_classified(
  self : AsyncPool[T],
  item : T,
  cls : @moonward.ErrorClass,
) -> Unit {
  match cls {
    @moonward.Broken => self.discard(item)
    @moonward.Refused | @moonward.Exceeded => self.release(item)
  }
}

///|
pub async fn[T, R] AsyncPool::with_resource(
  self : AsyncPool[T],
  body : async (T) -> R,
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
) -> R {
  let item = self.acquire(roll~, cpu~)
  let res : Result[R, Error] = Ok(body(item)) catch { e => Err(e) }
  match res {
    Ok(v) => {
      self.release(item)
      v
    }
    Err(e) => {
      self.release_classified(item, (self.classify)(e))
      raise e
    }
  }
}

///|
pub async fn[T] AsyncPool::evict(self : AsyncPool[T]) -> Int32 {
  let gone = self.pool.evict((self.now)())
  for item in gone {
    self.destroy_item(item)
  }
  gone.length()
}

///|
pub async fn[T] AsyncPool::close(self : AsyncPool[T]) -> Unit {
  self.closed = true
  self.wake_all()
  let gone = self.pool.close()
  for item in gone {
    self.destroy_item(item)
  }
}

///|
pub impl[T] @sync.AsyncClosable for AsyncPool[T] with fn close_async(self) {
  self.close()
}
