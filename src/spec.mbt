// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Open resource lifecycle contract for pooled resource types.
///
/// Implement `create` to allocate a resource. `validate`, `recycle`, and
/// `destroy` provide safe defaults so simple in-memory pooled types need zero
/// boilerplate.
pub(open) trait Lifecycle {
  async fn create() -> Self
  async fn validate(Self) -> Bool = _
  async fn recycle(Self) -> Bool = _
  async fn destroy(Self) -> Unit = _
}

///|
impl Lifecycle with fn validate(_self) {
  true
}

///|
impl Lifecycle with fn recycle(_self) {
  true
}

///|
impl Lifecycle with fn destroy(_self) {
  ()
}

///|
/// Open client-side load balancing strategy contract.
///
/// Returns the selected node index in `[0, count)`, or `-1` when no healthy
/// target is available. `on_feedback` defaults to a no-op for stateless
/// balancers such as round-robin or consistent hashing.
pub(open) trait Balancer {
  fn pick_node(Self, Int32, key~ : UInt64, now~ : Int64, roll~ : Double) -> Int32
  fn on_feedback(Self, Int32, Int64, Bool, Int64) -> Unit = _
}

///|
impl Balancer with fn on_feedback(_self, _index, _rtt_ns, _ok, _now) {
  ()
}
