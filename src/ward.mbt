// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// What stands in front of a pool's backend. Every part is optional and the
/// preset has none, which leaves the pool exactly as it is without a ward.
///
/// The four guards are about a backend that misbehaves. The limiter is about the
/// pool's own concurrency: it holds a lease for every loan, and the limit it keeps
/// moves with how long those loans take, so a quiet backend is allowed more at once
/// and a slow one fewer, under the same `size`.
pub(all) struct Ward {
  breaker : @moonward.Breaker?
  bucket : @moonward.Bucket?
  backoff : @moonward.Backoff?
  shedder : @moonward.Shedder?
  limiter : @moonward.Limiter?
}

///|
pub let ward : Ward = {
  breaker: None,
  bucket: None,
  backoff: None,
  shedder: None,
  limiter: None,
}

///|
pub fn Ward::new(
  breaker? : @moonward.Breaker,
  bucket? : @moonward.Bucket,
  backoff? : @moonward.Backoff,
  shedder? : @moonward.Shedder,
  limiter? : @moonward.Limiter,
) -> Ward {
  { breaker, bucket, backoff, shedder, limiter, }
}

///|
/// Resolve a base `Ward` config against flat overrides using `@moonknob` precedence.
#callsite(autofill(loc))
pub fn Ward::resolve(
  config~ : Ward = ward,
  breaker? : @moonward.Breaker,
  bucket? : @moonward.Bucket,
  backoff? : @moonward.Backoff,
  shedder? : @moonward.Shedder,
  limiter? : @moonward.Limiter,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Ward] = Ignore,
  loc~ : SourceLoc,
) -> Ward {
  let names : Array[String] = []
  let pick_opt = fn(name : String, base_has : Bool, given : Bool) -> Bool {
    if given && base_has {
      names.push(name)
      match wins {
        Extra => true
        Base => false
      }
    } else {
      given
    }
  }
  let merged : Ward = {
    breaker: if pick_opt(
        "breaker",
        config.breaker is Some(_),
        breaker is Some(_),
      ) {
      breaker
    } else {
      config.breaker
    },
    bucket: if pick_opt("bucket", config.bucket is Some(_), bucket is Some(_)) {
      bucket
    } else {
      config.bucket
    },
    backoff: if pick_opt(
        "backoff",
        config.backoff is Some(_),
        backoff is Some(_),
      ) {
      backoff
    } else {
      config.backoff
    },
    shedder: if pick_opt(
        "shedder",
        config.shedder is Some(_),
        shedder is Some(_),
      ) {
      shedder
    } else {
      config.shedder
    },
    limiter: if pick_opt(
        "limiter",
        config.limiter is Some(_),
        limiter is Some(_),
      ) {
      limiter
    } else {
      config.limiter
    },
  }
  clash.settle(
    config,
    merged,
    names,
    "Ward::resolve: config and arguments",
    loc~,
  )
}

///|
pub using @moonward {
  type Backoff,
  type Bucket,
  type ErrorClass,
  type Gate,
  type Jitter,
  type Sliding,
  backoff,
}
