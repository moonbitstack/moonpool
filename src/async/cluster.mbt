// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Multi-endpoint high-availability pool cluster combining per-backend
/// [`AsyncPool`] instances, an open [`@moonpool.Balancer`], and an
/// [`@moonpool.OutlierDetector`].
struct ClusterPool[K, T] {
  pools : Array[AsyncPool[T]]
  balancer : &@moonpool.Balancer
  outlier : @moonpool.OutlierDetector
  hash_key : (K) -> UInt64
  max_retries : Int32
  now : () -> Int64
}

///|
pub fn[K, T] ClusterPool::new(
  pools : Array[AsyncPool[T]],
  balancer : &@moonpool.Balancer,
  hash_key? : (K) -> UInt64,
  outlier? : @moonpool.OutlierDetector,
  outlier_config~ : @moonpool.OutlierConfig = @moonpool.outlier_config,
  max_retries~ : Int32 = 2,
  now? : () -> Int64,
) -> ClusterPool[K, T] {
  let now_fn = now.unwrap_or(default_now)
  let detector = match outlier {
    Some(d) => d
    None =>
      @moonpool.OutlierDetector::new(
        pools.length(),
        config=outlier_config,
        now=now_fn(),
      )
  }
  {
    pools,
    balancer,
    outlier: detector,
    hash_key: hash_key.unwrap_or(fn(_) { 0UL }),
    max_retries: if max_retries < 0 {
      0
    } else {
      max_retries
    },
    now: now_fn,
  }
}

///|
pub fn[K, T] ClusterPool::pool_count(self : ClusterPool[K, T]) -> Int32 {
  self.pools.length()
}

///|
pub fn[K, T] ClusterPool::pool_at(
  self : ClusterPool[K, T],
  index : Int32,
) -> AsyncPool[T]? {
  if index >= 0 && index < self.pools.length() {
    Some(self.pools[index])
  } else {
    None
  }
}

///|
pub fn[K, T] ClusterPool::outlier(
  self : ClusterPool[K, T],
) -> @moonpool.OutlierDetector {
  self.outlier
}

///|
pub fn[K, T] ClusterPool::is_ejected(
  self : ClusterPool[K, T],
  index : Int32,
) -> Bool {
  self.outlier.is_ejected(index, (self.now)())
}

///|
fn[K, T] ClusterPool::choose(
  self : ClusterPool[K, T],
  key : UInt64,
  now : Int64,
  roll : Double,
  skip : Array[Int32],
) -> Int32 {
  let n = self.pools.length()
  if n == 0 {
    return -1
  }
  let is_skipped = fn(idx : Int32) -> Bool {
    for s in skip {
      if s == idx {
        return true
      }
    }
    false
  }
  let primary = self.balancer.pick_node(n, key~, now~, roll~)
  if primary >= 0 &&
    primary < n &&
    !is_skipped(primary) &&
    !self.outlier.is_ejected(primary, now) &&
    !self.pools[primary].is_closed() {
    return primary
  }
  for offset = 0; offset < n; offset = offset + 1 {
    let idx = (if primary >= 0 { primary + offset } else { offset }) % n
    if !is_skipped(idx) &&
      !self.outlier.is_ejected(idx, now) &&
      !self.pools[idx].is_closed() {
      return idx
    }
  }
  -1
}

///|
/// Acquire a resource routed by `key`, skipping ejected backends.
pub async fn[K, T] ClusterPool::acquire_by_key(
  self : ClusterPool[K, T],
  key : K,
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
) -> (Int32, T) {
  let hashed = (self.hash_key)(key)
  let now = (self.now)()
  let idx = self.choose(hashed, now, roll, [])
  if idx < 0 {
    raise Shed
  }
  let item = self.pools[idx].acquire(roll~, cpu~)
  (idx, item)
}

///|
/// Acquire a resource using default key `0`.
pub async fn[K, T] ClusterPool::acquire(
  self : ClusterPool[K, T],
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
) -> (Int32, T) {
  let now = (self.now)()
  let idx = self.choose(0UL, now, roll, [])
  if idx < 0 {
    raise Shed
  }
  let item = self.pools[idx].acquire(roll~, cpu~)
  (idx, item)
}

///|
/// Execute `body` against a backend chosen by `key`, reporting RTT and error
/// classification to both the balancer and outlier detector. Automatically
/// fails over to another healthy node on `Broken` errors up to `max_retries`.
pub async fn[K, T, R] ClusterPool::with_key(
  self : ClusterPool[K, T],
  key : K,
  body : async (T) -> R,
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
) -> R {
  let hashed = (self.hash_key)(key)
  let tried : Array[Int32] = []
  let mut last_err : Error? = None
  for attempt = 0; attempt <= self.max_retries; attempt = attempt + 1 {
    let start = (self.now)()
    let idx = self.choose(hashed, start, roll, tried)
    if idx < 0 {
      break
    }
    tried.push(idx)
    let pool = self.pools[idx]
    let res : Result[R, Error] = Ok(pool.with_resource(body, roll~, cpu~)) catch {
      e => Err(e)
    }
    let finish = (self.now)()
    let rtt = if finish > start { finish - start } else { 0L }
    match res {
      Ok(val) => {
        self.balancer.on_feedback(idx, rtt, true, finish)
        ignore(self.outlier.record(idx, true, finish))
        return val
      }
      Err(err) => {
        let cls = (pool.classify)(err)
        let ok = !(cls is @moonward.Broken)
        self.balancer.on_feedback(idx, rtt, ok, finish)
        ignore(self.outlier.record_class(idx, cls, finish))
        last_err = Some(err)
        if ok {
          raise err
        }
      }
    }
  }
  match last_err {
    Some(err) => raise err
    None => raise Shed
  }
}

///|
pub async fn[K, T, R] ClusterPool::with_resource(
  self : ClusterPool[K, T],
  body : async (T) -> R,
  roll~ : Double = 0.5,
  cpu~ : Int32 = 0,
) -> R {
  let tried : Array[Int32] = []
  let mut last_err : Error? = None
  for attempt = 0; attempt <= self.max_retries; attempt = attempt + 1 {
    let start = (self.now)()
    let idx = self.choose(0UL, start, roll, tried)
    if idx < 0 {
      break
    }
    tried.push(idx)
    let pool = self.pools[idx]
    let res : Result[R, Error] = Ok(pool.with_resource(body, roll~, cpu~)) catch {
      e => Err(e)
    }
    let finish = (self.now)()
    let rtt = if finish > start { finish - start } else { 0L }
    match res {
      Ok(val) => {
        self.balancer.on_feedback(idx, rtt, true, finish)
        ignore(self.outlier.record(idx, true, finish))
        return val
      }
      Err(err) => {
        let cls = (pool.classify)(err)
        let ok = !(cls is @moonward.Broken)
        self.balancer.on_feedback(idx, rtt, ok, finish)
        ignore(self.outlier.record_class(idx, cls, finish))
        last_err = Some(err)
        if ok {
          raise err
        }
      }
    }
  }
  match last_err {
    Some(err) => raise err
    None => raise Shed
  }
}

///|
pub async fn[K, T] ClusterPool::close(self : ClusterPool[K, T]) -> Unit {
  for pool in self.pools {
    pool.close()
  }
}

///|
pub impl[K, T] @sync.AsyncClosable for ClusterPool[K, T] with fn close_async(
  self,
) {
  self.close()
}
