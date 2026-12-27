// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Every resource that is out on loan, with how long it has been out.
///
/// A pool cannot know which loan was forgotten: only the caller knows how long its
/// own work may take. So the pool tells the truth and the caller sets the
/// threshold — anything held longer than that is a leak to log against the item.
pub fn[T] Pool::loans(self : Pool[T], now : Int64) -> Array[Lent[T]] {
  let out : Array[Lent[T]] = []
  for loan in self.out {
    out.push({ item: loan.item, held: { nanos: now - loan.since, }, })
  }
  out
}

///|
/// Hand one back, keeping the birth it was lent with.
///
/// `false` means the pool did not keep it and the caller should close it: there were
/// already enough idle. A resource that is broken goes to [`Pool::drop`] instead,
/// because a pool that kept it would hand it to the next caller.
///
/// A resource the pool does not recognise is one made after a `Make` without
/// [`Pool::made`] being called: it fills the room `take` reserved and is taken as
/// born `now`.
///
/// One the pool is already holding idle answers `false` as well: a resource handed
/// back twice would otherwise sit in two seats, and a later `take` would lend the same
/// handle to two callers.
pub fn[T] Pool::give(self : Pool[T], item : T, now : Int64) -> Bool {
  if self.resting(item) {
    return false
  }
  let loan = self.recall(item, now)
  if loan.ticket is Some(t) {
    t.pass(now)
  }
  if loan.lease is Some(l) {
    l.pass(now)
  }
  if self.limits.idle > 0 && self.free.length() >= self.limits.idle {
    return false
  }
  self.free.push({
    item,
    born: loan.born,
    expires_at: loan.expires_at,
    rested: now,
  })
  true
}

///|
/// Say a lent resource is not coming back, because it broke.
///
/// This is what keeps the live count honest: without it a failed connection would
/// hold a slot for ever and the pool would stop making new ones.
pub fn[T] Pool::drop(self : Pool[T], item : T) -> Unit {
  let loan = self.recall(item, 0L)
  if loan.ticket is Some(t) {
    t.fail()
  }
  if loan.lease is Some(l) {
    l.ignore()
  }
}

///|
/// Return or discard a lent resource according to a classified error.
///
/// `Broken` drops the slot (`false`); `Refused` and `Exceeded` treat the
/// resource itself as healthy and hand it back via [`Pool::give`].
pub fn[T] Pool::release_classified(
  self : Pool[T],
  item : T,
  now : Int64,
  cls : @moonward.ErrorClass,
) -> Bool {
  match cls {
    @moonward.Broken => {
      self.drop(item)
      false
    }
    @moonward.Refused | @moonward.Exceeded => self.give(item, now)
  }
}

///|
/// Return or discard a lent resource according to an [`ErrorClassified`] error.
pub fn[T, E : @moonward.ErrorClassified] Pool::release_error(
  self : Pool[T],
  item : T,
  now : Int64,
  err : E,
) -> Bool {
  self.release_classified(
    item,
    now,
    @moonward.ErrorClassified::error_class(err),
  )
}

///|
/// Every idle resource that has sat longer than `keep` or lived longer than its
/// (optionally jittered) `life`, removed from the pool and handed back for the
/// caller to close.
///
/// Called on a timer by whoever owns the runtime. `take` hands a stale one back too,
/// so a resource is never lost for want of the timer having run.
pub fn[T] Pool::evict(self : Pool[T], now : Int64) -> Array[T] {
  let gone : Array[T] = []
  let keep : Array[Resting[T]] = []
  for rested in self.free {
    if self.expired(rested.born, rested.expires_at, rested.rested, now) {
      gone.push(rested.item)
    } else {
      keep.push(rested)
    }
  }
  self.free.clear()
  for rested in keep {
    self.free.push(rested)
  }
  self.retired += gone.length().to_int64()
  gone
}

///|
/// Everything the pool holds idle, emptied out for the caller to close — what a
/// shutdown does. Lent resources are the borrowers' to return; each comes back
/// through `give` and can be closed then.
pub fn[T] Pool::close(self : Pool[T]) -> Array[T] {
  let out : Array[T] = []
  for rested in self.free {
    out.push(rested.item)
  }
  self.free.clear()
  out
}

///|
/// Take a lent resource off the books, answering the loan it was lent with.
///
/// Uses swap-removal for O(1) slot release once located. One the pool never lent
/// answers `fallback` for its birth, and takes over the oldest reservation if
/// there is one: it is the resource a `Make` asked for, coming back without
/// having been registered.
fn[T] Pool::recall(self : Pool[T], item : T, fallback : Int64) -> Loan[T] {
  let last = self.out.length() - 1
  for i, lent in self.out {
    if physical_equal(lent.item, item) {
      if i < last {
        self.out[i] = self.out[last]
      }
      self.out.pop() |> ignore
      return lent
    }
  }
  let reserved = self.reservation()
  let life_ns = self.limits.effective_life(reserved.roll)
  let expires_at = if life_ns > 0L { fallback + life_ns } else { 0L }
  {
    item,
    born: fallback,
    expires_at,
    since: fallback,
    ticket: reserved.ticket,
    lease: reserved.lease,
  }
}

///|
/// Whether this very resource is already sitting idle.
fn[T] Pool::resting(self : Pool[T], item : T) -> Bool {
  for rested in self.free {
    if physical_equal(rested.item, item) {
      return true
    }
  }
  false
}

///|
/// Whether the pool already holds this very resource, idle or lent.
fn[T] Pool::holds(self : Pool[T], item : T) -> Bool {
  if self.resting(item) {
    return true
  }
  for loan in self.out {
    if physical_equal(loan.item, item) {
      return true
    }
  }
  false
}

///|
/// Whether a resource born at `born` with deadline `expires_at` and idle since
/// `rested` is too old to hand out.
fn[T] Pool::expired(
  self : Pool[T],
  born : Int64,
  expires_at : Int64,
  rested : Int64,
  now : Int64,
) -> Bool {
  if self.limits.keep.nanos > 0L && now - rested >= self.limits.keep.nanos {
    return true
  }
  if expires_at > 0L {
    return now >= expires_at
  }
  if self.limits.life.nanos > 0L && now - born >= self.limits.life.nanos {
    return true
  }
  false
}

///|
/// Acquire or make a resource from `self`, execute `f`, and automatically
/// return the resource via `give` in `defer` even if `f` raises.
#callsite(autofill(loc))
pub fn[T, R] Pool::with_lease(
  self : Pool[T],
  now : Int64,
  make : () -> T raise,
  f : (T) -> R raise,
  on_stale~ : (T) -> Unit = fn(_) { () },
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
  loc~ : SourceLoc,
) -> R? raise {
  ignore(loc)
  let mut item : T? = None
  while item is None {
    match self.take(now, roll~, cpu~) {
      Ready(x) => item = Some(x)
      Stale(old) => on_stale(old)
      Make => {
        let x = make()
        self.made(x, now)
        item = Some(x)
      }
      Wait | Later(_) | Shed => return None
    }
  }
  let x = item.unwrap()
  defer ignore(self.give(x, now))
  Some(f(x))
}
