// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Zero-memory Lamping-Veach jump consistent hash.
///
/// Maps `key` into `[0, buckets)` with minimal key reassignment when `buckets`
/// changes. Returns `-1` when `buckets <= 0`.
pub fn jump_hash(key : UInt64, buckets : Int32) -> Int32 {
  if buckets <= 0 {
    return -1
  }
  let mut k = key
  let mut b : Int64 = -1L
  let mut j : Int64 = 0L
  let n = buckets.to_int64()
  while j < n {
    b = j
    k = k * 2862933555777941757UL + 1UL
    let denom = ((k >> 33) + 1UL).to_double()
    j = ((b + 1L).to_double() * (2147483648.0 / denom)).to_int64()
  }
  b.to_int()
}

///|
fn fnv64(text : String, seed : UInt64) -> UInt64 {
  let mut h = seed
  for i = 0; i < text.length(); i = i + 1 {
    h = h ^ text[i].to_uint64()
    h = h * 1099511628211UL
  }
  h
}

///|
fn splitmix64(x : UInt64) -> UInt64 {
  let mut z = x + 0x9e3779b97f4a7c15UL
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
/// Google Maglev O(1) lookup-table consistent hash router.
///
/// Builds a full prime-sized lookup table (default `65537`) from per-node
/// double-hash permutations so lookups are a single array read with minimal
/// disruption when backends join or leave.
struct Maglev {
  table_size : Int32
  nodes : Array[String]
  table : Array[Int32]
}

///|
pub fn Maglev::new(
  nodes : Array[String],
  table_size~ : Int32 = 65537,
) -> Maglev {
  let m = if table_size > 1 { table_size } else { 65537 }
  let maglev : Maglev = { table_size: m, nodes: [], table: [], }
  maglev.rebuild(nodes)
  maglev
}

///|
/// Rebuild the lookup table for a new list of node identifiers.
pub fn Maglev::rebuild(self : Maglev, nodes : Array[String]) -> Unit {
  self.nodes.clear()
  for name in nodes {
    self.nodes.push(name)
  }
  self.table.clear()
  let n = self.nodes.length()
  let m = self.table_size
  if n == 0 {
    return
  }
  let m_u = m.to_uint64()
  let m1_u = (m - 1).to_uint64()
  let offsets : Array[Int32] = []
  let skips : Array[Int32] = []
  let next : Array[Int32] = []
  for name in self.nodes {
    let h1 = splitmix64(fnv64(name, 14695981039346656037UL))
    let h2 = splitmix64(
      fnv64(name, 0xcbf29ce484222325UL ^ 0x9e3779b97f4a7c15UL),
    )
    offsets.push((h1 % m_u).to_int())
    skips.push((h2 % m1_u + 1UL).to_int())
    next.push(0)
  }
  for i = 0; i < m; i = i + 1 {
    self.table.push(-1)
  }
  let mut filled = 0
  while filled < m {
    for i = 0; i < n; i = i + 1 {
      let mut c = ((
        offsets[i].to_int64() + next[i].to_int64() * skips[i].to_int64()
      ) %
      m.to_int64()).to_int()
      while self.table[c] >= 0 {
        next[i] += 1
        c = ((offsets[i].to_int64() + next[i].to_int64() * skips[i].to_int64()) %
        m.to_int64()).to_int()
      }
      self.table[c] = i
      next[i] += 1
      filled += 1
      if filled == m {
        return
      }
    }
  }
}

///|
pub fn Maglev::len(self : Maglev) -> Int32 {
  self.nodes.length()
}

///|
pub fn Maglev::table_len(self : Maglev) -> Int32 {
  self.table.length()
}

///|
/// O(1) lookup returning the backend index in `[0, len)`, or `-1` when empty.
pub fn Maglev::lookup(self : Maglev, key : UInt64) -> Int32 {
  let m = self.table.length()
  if m == 0 {
    return -1
  }
  let idx = (splitmix64(key) % m.to_uint64()).to_int()
  self.table[idx]
}

///|
/// O(1) lookup returning the backend node name, or `None` when empty.
pub fn Maglev::lookup_name(self : Maglev, key : UInt64) -> String? {
  let idx = self.lookup(key)
  if idx < 0 || idx >= self.nodes.length() {
    None
  } else {
    Some(self.nodes[idx])
  }
}

///|
pub impl Balancer for Maglev with fn pick_node(
  self,
  count : Int32,
  key~ : UInt64,
  now~ : Int64,
  roll~ : Double,
) -> Int32 {
  ignore(now)
  ignore(roll)
  if count <= 0 {
    return -1
  }
  let idx = self.lookup(key)
  if idx >= 0 && idx < count {
    idx
  } else {
    jump_hash(key, count)
  }
}
