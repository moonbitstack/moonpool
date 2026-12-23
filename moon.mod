name = "moonbitstack/moonpool"

version = "0.6.0"

readme = "README.md"

repository = "https://github.com/moonbitstack/moonpool"

license = "Apache-2.0"

keywords = [
  "pool",
  "resource-pool",
  "connection-pool",
  "object-pool",
  "backoff",
  "retry",
  "exponential-backoff",
  "flow-control",
  "circuit-breaker",
  "limits",
  "load-balancing",
  "round-robin",
  "power-of-two-choices",
  "weighted",
  "metrics",
  "observability",
  "leak-detection",
  "adaptive-concurrency",
  "concurrency-limit",
  "reproducible",
  "deadpool",
  "bb8",
  "hikaricp",
]

description = "Resource pools, backoff retries and flow control for MoonBit."

import {
  "moonbitstack/moondate@0.3.0",
  "moonbitstack/moonknob@0.4.0",
  "moonbitstack/moonward@0.4.0",
  "moonbitstack/moonsync@0.3.0",
  "moonbitlang/async@0.22.11",
}

source = "src"
