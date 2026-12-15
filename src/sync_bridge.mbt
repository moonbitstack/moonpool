// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Integrates `Pool[T]` with `@moonsync.Closable` so pools can be registered
/// directly with `@moonsync.Scope::manage(pool)` for automatic cleanup.
pub impl[T] @sync.Closable for Pool[T] with fn close_sync(self) {
  ignore(self.close())
}

///|
/// Takes a resource using a `@moonsync.Clock` implementation.
pub fn[T, C : @sync.Clock] Pool::take_with_clock(
  self : Pool[T],
  clock : C,
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
) -> Taken[T] {
  self.take(clock.now_ns(), roll~, cpu~)
}

///|
/// Records successful creation using a `@moonsync.Clock`.
pub fn[T, C : @sync.Clock] Pool::made_with_clock(
  self : Pool[T],
  item : T,
  clock : C,
) -> Unit {
  self.made(item, clock.now_ns())
}

///|
/// Returns a resource using a `@moonsync.Clock`.
pub fn[T, C : @sync.Clock] Pool::give_with_clock(
  self : Pool[T],
  item : T,
  clock : C,
) -> Bool {
  self.give(item, clock.now_ns())
}

///|
/// Evicts expired idle resources using a `@moonsync.Clock`.
pub fn[T, C : @sync.Clock] Pool::evict_with_clock(
  self : Pool[T],
  clock : C,
) -> Array[T] {
  self.evict(clock.now_ns())
}
