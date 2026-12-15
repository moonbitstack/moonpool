// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Errors raised by [`AsyncPool`] when an acquisition cannot be satisfied.
#derive(Eq, Debug)
pub(all) suberror PoolError {
  Closed
  Shed
  Timeout
  Exhausted
}

///|
pub impl Show for PoolError with fn output(self, logger) {
  match self {
    Closed => logger.write_string("Closed")
    Shed => logger.write_string("Shed")
    Timeout => logger.write_string("Timeout")
    Exhausted => logger.write_string("Exhausted")
  }
}

///|
pub extend PoolError with Show::{output, to_string}

///|
pub impl @moonward.ErrorClassified for PoolError with fn error_class(self) {
  match self {
    Closed => @moonward.Broken
    Shed | Timeout | Exhausted => @moonward.Exceeded
  }
}

///|
pub extend PoolError with @moonward.ErrorClassified::{error_class}

///|
priv struct Waiter {
  cond : @masync.CondVar
  mut cancelled : Bool
}

///|
/// Asynchronous, cooperative resource pool built directly on [`@moonpool.Pool`].
///
/// Manages creation, optional health checks, FIFO waiter wakeups on release or
/// discard, and automatic `Broken` eviction via `@moonward.ErrorClass`.
pub struct AsyncPool[T] {
  priv pool : @moonpool.Pool[T]
  priv create : async () -> T
  priv destroy : (async (T) -> Unit)?
  priv health : (async (T) -> Bool)?
  priv classify : (Error) -> @moonward.ErrorClass
  priv now : () -> Int64
  priv sleep : async (Int64) -> Unit
  priv wait_timeout : @moondate.Span?
  priv waiters : Array[Waiter]
  priv mut closed : Bool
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
/// Construct an asynchronous resource pool wrapping `@moonpool.Pool`.
pub fn[T] AsyncPool::new(
  create : async () -> T,
  destroy? : async (T) -> Unit,
  health? : async (T) -> Bool,
  classify? : (Error) -> @moonward.ErrorClass,
  limits~ : @moonpool.Limits = @moonpool.limits,
  ward~ : @moonpool.Ward = @moonpool.ward,
  now? : () -> Int64,
  sleep? : async (Int64) -> Unit,
  wait_timeout? : @moondate.Span,
) -> AsyncPool[T] {
  {
    pool: @moonpool.Pool::new(limits~, ward~),
    create,
    destroy,
    health,
    classify: classify.unwrap_or(default_classify),
    now: now.unwrap_or(default_now),
    sleep: sleep.unwrap_or(default_sleep),
    wait_timeout,
    waiters: [],
    closed: false,
  }
}

///|
/// Construct an asynchronous resource pool driven by a `@moonsync.Clock`.
pub fn[T, C : @sync.Clock] AsyncPool::from_clock(
  clock : C,
  create : async () -> T,
  destroy? : async (T) -> Unit,
  health? : async (T) -> Bool,
  classify? : (Error) -> @moonward.ErrorClass,
  limits~ : @moonpool.Limits = @moonpool.limits,
  ward~ : @moonpool.Ward = @moonpool.ward,
  sleep? : async (Int64) -> Unit,
  wait_timeout? : @moondate.Span,
) -> AsyncPool[T] {
  AsyncPool::new(
    create,
    destroy?,
    health?,
    classify?,
    limits~,
    ward~,
    now=() => clock.now_ns(),
    sleep?,
    wait_timeout?,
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
pub fn[T] AsyncPool::is_closed(self : AsyncPool[T]) -> Bool {
  self.closed
}

///|
pub fn[T] AsyncPool::pending_waiters(self : AsyncPool[T]) -> Int32 {
  let mut count = 0
  for w in self.waiters {
    if !w.cancelled {
      count += 1
    }
  }
  count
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
  while self.waiters.length() > 0 {
    let w = self.waiters.remove(0)
    if !w.cancelled {
      w.cond.signal()
      return
    }
  }
}

///|
fn[T] AsyncPool::wake_all(self : AsyncPool[T]) -> Unit {
  while self.waiters.length() > 0 {
    let w = self.waiters.remove(0)
    if !w.cancelled {
      w.cond.signal()
    }
  }
}

///|
async fn[T] AsyncPool::wait_for_slot(self : AsyncPool[T]) -> Unit {
  let waiter : Waiter = { cond: @masync.CondVar::Cond(), cancelled: false, }
  self.waiters.push(waiter)
  match self.wait_timeout {
    Some(span) if span.nanos > 0L => {
      let ms = ((span.nanos + 999_999L) / 1_000_000L).to_int()
      let timeout_ms = if ms > 0 { ms } else { 1 }
      @masync.with_timeout(timeout_ms, async fn() { waiter.cond.wait() }) catch {
        _ => {
          waiter.cancelled = true
          raise Timeout
        }
      }
    }
    _ => waiter.cond.wait()
  }
}

///|
/// Acquire a healthy resource from the pool, creating or waiting as needed.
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
/// Return a healthy resource to the pool, destroying it if idle capacity is full
/// or the pool is already closed.
pub async fn[T] AsyncPool::release(self : AsyncPool[T], item : T) -> Unit {
  if self.closed {
    self.pool.drop(item)
    self.destroy_item(item)
    self.wake_one()
    return
  }
  let kept = self.pool.give(item, (self.now)())
  if !kept {
    self.destroy_item(item)
  }
  self.wake_one()
}

///|
/// Discard a broken resource from the pool and wake the next waiter.
pub async fn[T] AsyncPool::discard(self : AsyncPool[T], item : T) -> Unit {
  self.pool.drop(item)
  self.destroy_item(item)
  self.wake_one()
}

///|
/// Return or discard a resource according to an `@moonward.ErrorClass`.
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
/// Borrow a resource for `body`, releasing on success or classifying any error
/// via `classify` to decide whether to return or discard the slot.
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
/// Evict expired idle resources and run `destroy` on each.
pub async fn[T] AsyncPool::evict(self : AsyncPool[T]) -> Int32 {
  let gone = self.pool.evict((self.now)())
  for item in gone {
    self.destroy_item(item)
  }
  gone.length()
}

///|
/// Mark the pool closed, wake all pending waiters with `PoolError::Closed`, and
/// destroy all currently idle resources.
pub async fn[T] AsyncPool::close(self : AsyncPool[T]) -> Unit {
  self.closed = true
  self.wake_all()
  let gone = self.pool.close()
  for item in gone {
    self.destroy_item(item)
  }
}
