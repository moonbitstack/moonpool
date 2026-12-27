// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// What a pool answers when asked for a resource.
///
/// It never blocks and never opens anything: waiting and connecting both need a
/// runtime, and this package has none. `Make` is the pool saying there is room for
/// another, and reserving it; `Wait` is it saying there is not, and the caller's
/// queue decides what that means. `Stale` is an idle resource too old to use, handed
/// back so the caller can close it before asking again.
///
/// The last two come only from a [`Ward`]: `Later` is making held back for that
/// long, by the bucket or by backoff after a failure; `Shed` is the breaker
/// refusing new connections to a failing backend, or the shedder refusing to lend
/// while the process is overloaded. A ward's limiter can answer `Wait` as well, when
/// the concurrency it allows is already out on loan.
pub(all) enum Taken[T] {
  Ready(T)
  Stale(T)
  Make
  Wait
  Later(@moondate.Span)
  Shed
}

///|
/// An idle resource: what it is, when it was made, its jittered expiry time, and
/// when it last came back.
priv struct Resting[T] {
  item : T
  born : Int64
  expires_at : Int64
  rested : Int64
}

///|
/// A resource out on loan: its birth and jittered expiry survive the loan,
/// `since` is when this loan began, and the ward's promise and lease are settled
/// when it comes back.
priv struct Loan[T] {
  item : T
  born : Int64
  expires_at : Int64
  since : Int64
  ticket : @moonward.Ticket?
  lease : @moonward.Lease?
}

///|
/// A `Make` that has not ended yet: the room it reserved, the jitter roll saved
/// for staggered lifetime assignment, and what the ward holds until settled.
priv struct Reserved {
  roll : Double
  promise : @moonward.Promise?
  ticket : @moonward.Ticket?
  lease : @moonward.Lease?
}

///|
/// The bookkeeping of holding a limited number of things.
///
/// It does not open, close, or wait — a caller with a runtime does all three. What
/// it knows is how many are live, which are idle, which are lent and since when
/// each was made, and which have sat or lived long enough to be let go.
///
/// Time is passed in nanoseconds; only differences are used.
/// Lent resources are matched on return by physical identity.
struct Pool[T] {
  limits : Limits
  ward : Ward
  free : Array[Resting[T]]
  out : Array[Loan[T]]
  making : Array[Reserved]
  mut made : Int64
  mut failed : Int64
  mut loans : Int64
  mut reused : Int64
  mut retired : Int64
  mut waited : Int64
  mut deferred : Int64
  mut shed : Int64
  mut failures : Int32
  mut hold : Int64
}

///|
/// An empty pool.
pub fn[T] Pool::new(limits~ : Limits = limits, ward~ : Ward = ward) -> Pool[T] {
  {
    limits,
    ward,
    free: [],
    out: [],
    making: [],
    made: 0L,
    failed: 0L,
    loans: 0L,
    reused: 0L,
    retired: 0L,
    waited: 0L,
    deferred: 0L,
    shed: 0L,
    failures: 0,
    hold: 0L,
  }
}

///|
/// How many resources exist right now: idle, lent, and being made.
pub fn[T] Pool::live(self : Pool[T]) -> Int32 {
  self.free.length() + self.out.length() + self.making.length()
}

///|
/// How many are sitting idle.
pub fn[T] Pool::idle(self : Pool[T]) -> Int32 {
  self.free.length()
}

///|
/// How many are lent out or being made.
pub fn[T] Pool::busy(self : Pool[T]) -> Int32 {
  self.out.length() + self.making.length()
}

///|
/// How many additional resources should be pre-warmed to reach `min_idle`
/// without exceeding `size` (or `idle` when set).
pub fn[T] Pool::deficit(self : Pool[T]) -> Int32 {
  if self.limits.min_idle <= 0 {
    return 0
  }
  let mut target = self.limits.min_idle
  if self.limits.size > 0 && target > self.limits.size {
    target = self.limits.size
  }
  if self.limits.idle > 0 && target > self.limits.idle {
    target = self.limits.idle
  }
  let live = self.live()
  if target > live {
    target - live
  } else {
    0
  }
}

///|
/// The gauges and counters together, as one reading.
pub fn[T] Pool::books(self : Pool[T]) -> Books {
  {
    live: self.live(),
    idle: self.idle(),
    busy: self.busy(),
    made: self.made,
    failed: self.failed,
    loans: self.loans,
    reused: self.reused,
    retired: self.retired,
    waited: self.waited,
    deferred: self.deferred,
    shed: self.shed,
  }
}

///|
/// Take one, or be told to make one, or to wait — or be handed one that is too old
/// to use.
///
/// The most recently returned resource is handed out first. That is not arbitrary:
/// a warm connection is likelier to still be good than a cold one, and handing out
/// the newest lets the oldest age past `keep` and be evicted, which is how a pool
/// shrinks after a burst.
///
/// `Stale` is an idle resource past its age. It is already out of the pool and out
/// of the count; the caller closes it and takes again. Handing it back rather than
/// dropping it is the point — a pool that discarded it silently would leak whatever
/// it holds whenever the eviction timer had not run first.
#callsite(autofill(loc))
pub fn[T] Pool::take(
  self : Pool[T],
  now : Int64,
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
  loc~ : SourceLoc,
) -> Taken[T] {
  ignore(loc)
  if self.free.last() is Some(rested) &&
    self.expired(rested.born, rested.expires_at, rested.rested, now) {
    self.free.pop() |> ignore
    self.retired += 1
    return Stale(rested.item)
  }
  let ticket = match self.ward.shedder {
    Some(shedder) =>
      match shedder.allow(now, cpu) {
        Some(ticket) => Some(ticket)
        None => {
          self.shed += 1
          return Shed
        }
      }
    None => None
  }
  let lease = match self.ward.limiter {
    Some(limiter) =>
      match limiter.acquire(now) {
        Some(lease) => Some(lease)
        None => {
          if ticket is Some(t) {
            t.fail()
          }
          self.waited += 1
          return Wait
        }
      }
    None => None
  }
  if self.free.pop() is Some(rested) {
    self.out.push({
      item: rested.item,
      born: rested.born,
      expires_at: rested.expires_at,
      since: now,
      ticket,
      lease,
    })
    self.loans += 1
    self.reused += 1
    return Ready(rested.item)
  }
  let refuse = (taken : Taken[T]) => {
    if ticket is Some(t) {
      t.fail()
    }
    if lease is Some(l) {
      l.ignore()
    }
    taken
  }
  if self.limits.size > 0 && self.live() >= self.limits.size {
    self.waited += 1
    return refuse(Wait)
  }
  if now < self.hold {
    self.deferred += 1
    return refuse(Later({ nanos: self.hold - now, }))
  }
  if self.ward.bucket is Some(bucket) && !bucket.take(now) {
    self.deferred += 1
    return refuse(Later(bucket.next(now)))
  }
  let promise = match self.ward.breaker {
    Some(breaker) =>
      match breaker.allow(now, roll) {
        Some(promise) => Some(promise)
        None => {
          self.shed += 1
          return refuse(Shed)
        }
      }
    None => None
  }
  self.making.push({ roll, promise, ticket, lease, })
  Make
}

///|
/// Register a resource made after `take` said `Make`, as lent and born `now`.
///
/// A handle the pool already holds is not loaned twice: the registration counts, the
/// reservation it came with is settled, and the loan the pool already had stands. One
/// handle lent twice would be two loans to close with one `give`, which is a slot lost
/// for good.
pub fn[T] Pool::made(self : Pool[T], item : T, now : Int64) -> Unit {
  let reserved = self.reservation()
  if reserved.promise is Some(p) {
    p.pass(now)
  }
  self.made += 1
  self.failures = 0
  self.hold = 0L
  if self.holds(item) {
    if reserved.ticket is Some(t) {
      t.pass(now)
    }
    if reserved.lease is Some(l) {
      l.ignore()
    }
    return
  }
  let life_ns = self.limits.effective_life(reserved.roll)
  let expires_at = if life_ns > 0L { now + life_ns } else { 0L }
  self.loans += 1
  self.out.push({
    item,
    born: now,
    expires_at,
    since: now,
    ticket: reserved.ticket,
    lease: reserved.lease,
  })
}

///|
/// Give back a reservation that did not become a resource: the attempt to make
/// it failed. The breaker counts the failure, and with a `Backoff` in the ward
/// no `Make` is handed out again until its delay has passed; `roll` draws the
/// jitter.
///
/// The limiter that let the attempt through is released without a sample: the
/// breaker is what owns a backend that will not connect, and counting the same
/// failure in two places would shrink the pool twice for one cause.
pub fn[T] Pool::unmade(
  self : Pool[T],
  now : Int64,
  roll~ : Double = 0.5,
) -> Unit {
  let reserved = self.reservation()
  if reserved.promise is Some(p) {
    p.fail(now)
  }
  if reserved.ticket is Some(t) {
    t.fail()
  }
  if reserved.lease is Some(l) {
    l.ignore()
  }
  self.failed += 1
  self.failures += 1
  if self.ward.backoff is Some(backoff) {
    self.hold = now + backoff.delay(self.failures, random=roll).nanos
  }
}

///|
/// Register a freshly pre-warmed resource directly into the idle stack without
/// loaning it out, respecting `size`, `idle`, and `life_jitter`.
pub fn[T] Pool::warm(
  self : Pool[T],
  item : T,
  now : Int64,
  roll~ : Double = 0.5,
) -> Bool {
  if self.limits.size > 0 && self.live() >= self.limits.size {
    return false
  }
  if self.limits.idle > 0 && self.free.length() >= self.limits.idle {
    return false
  }
  if self.holds(item) {
    return false
  }
  let life_ns = self.limits.effective_life(roll)
  let expires_at = if life_ns > 0L { now + life_ns } else { 0L }
  self.made += 1
  self.free.push({ item, born: now, expires_at, rested: now, })
  true
}

///|
/// The oldest reservation and what the ward holds for it, or nothing at all
/// when there is none.
fn[T] Pool::reservation(self : Pool[T]) -> Reserved {
  if self.making.length() == 0 {
    { roll: 1.0, promise: None, ticket: None, lease: None, }
  } else {
    self.making.remove(0)
  }
}
