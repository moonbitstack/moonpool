<h1 align="center">moonpool</h1>

<p align="center"><b>A pool that answers, and leaves the acting to you.</b></p>

<p align="center">
  Which resource to lend, when to open another, which to retire, and when to refuse —<br>
  with the clock and the randomness passed in, so every run is reproducible.
</p>

<p align="center">
  <a href="https://moonbitstack.github.io/moonpool/">Home</a> ·
  <a href="https://moonbitstack.github.io/moonpool/guide.html">Guide</a> ·
  <a href="https://moonbitstack.github.io/moonpool/api.html">API</a> ·
  <a href="https://mooncakes.io/docs/moonbitstack/moonpool">mooncakes</a>
</p>

---

```moonbit
// Here a connection is just its number; any type works.
let pool : @moonpool.Pool[Int] = @moonpool.Pool::new(
  limits=@moonpool.Limits::new(size=20),
)
let now = 0L
match pool.take(now, roll=0.42) {
  Ready(conn) => ignore(pool.give(conn, now))   // lend, then take it back
  Stale(conn) => ignore(conn)                   // too old: close it, ask again
  Make => pool.made(1, now)                     // open one; unmade(now) if that fails
  Wait => ()                                    // all in use: queue the caller
  Later(wait) => ignore(wait)                   // making is held back this long
  Shed => ()                                    // fail now: the backend or the host said no
}
```

## Six answers

| | Means | What the caller does |
|:--|:--|:--|
| `Ready(conn)` | An idle resource, the most recently returned one | Use it, then `give` it back |
| `Stale(conn)` | An idle resource past its age | Close it, then `take` again |
| `Make` | There is room, and it is reserved | Open one, then `made` — or `unmade` if that fails |
| `Wait` | Every live slot is in use | Queue the caller; the pool has no queue of its own |
| `Later(span)` | Making is held back | Try again after that span |
| `Shed` | Refuse | Fail fast |

## The four limits

| | Preset | What it decides |
|:--|:--|:--|
| `size` | 10 | How many may be live at once: idle, lent, and being made |
| `idle` | 10 | How many may sit idle; `give` answers `false` when that many are already there |
| `keep` | 30 min | How long an idle resource may sit before it is retired |
| `life` | `forever` | How long a resource may live at all, however busy it has been |

Zero means no limit for the two ages. `Limits::new` takes any of them by name, and
`{ ..limits, size: 32 }` changes one and keeps the rest.

## Nothing is lost

`take` hands an idle resource past its age back as `Stale` rather than skipping it, so a
caller closes it whether or not the eviction timer has run. A resource is recognised on its
way back by identity, not by arrival: `give` does not reset its birth, so `life` retires a
connection that has been reused all along. A broken one goes to `drop`, which is what keeps
the live count honest.

## The books

`live`, `idle` and `busy` say what the pool holds now. `books` says that and what it has
done, as counters that only rise — so two readings say what happened between them.

```moonbit
let counted : @moonpool.Pool[Int] = @moonpool.Pool::new(
  limits=@moonpool.Limits::new(size=8),
)
ignore(counted.take(0L))
counted.made(1, 0L)
ignore(counted.give(1, 100_000_000L))
ignore(counted.take(200_000_000L))
let books = counted.books()
assert_eq(books.live, 1)
assert_eq(books.loans, 2L)
assert_eq(books.reused, 1L)
// One was made for the asker; the other came out of idle.
assert_eq(books.made, 1L)
```

`loans` answers the other half: not how many are out, but which, and for how long. How long
a caller's work may take is the caller's to say, so the pool only reports.

```moonbit
for loan in counted.loans(500_000_000L) {
  assert_eq(loan.item, 1)
  assert_eq(loan.held, @moondate.Span::new(millis=300L))
}
```

## Around the pool

A ward can stand in front of the backend: a breaker that refuses new connections at the rate
a failing one deserves, a bucket that spaces makes out, backoff after a make that failed, a
shedder that stops lending while the host is hot, and a limiter that holds a lease for every
loan and moves its ceiling with how long they take. Every part is optional, and a pool with
an empty ward behaves exactly as a pool without one. `pick` chooses between several pools to
one service: two drawn at random, the one that refuses less, then the one with fewer in use. `RoundRobin` and
`Weighted` choose between targets with no pools behind them, by turns and by share.

## Conformance

A pool has no standard to conform to, so its decisions are compared with the answers of two
implementations written by other people, in other languages. The same steps — take at a
given moment, hand back, give up on a broken one — are run against each of them and against
this package, and every hand-out has to be the same resource, with the same number idle and
live after it.

| Reference | What it ran | Hand-outs compared | Result |
|:--|:--|--:|:--|
| SQLAlchemy 2.0.44 `QueuePool` | four plans, thirty traces | 233 | all: same resource, same counts |
| node-generic-pool 3.9.0 | four plans, thirty traces, ten traces with a dropped resource | 301 | all: same resource, same counts |

The four plans pin one decision each: reuse order, the ceiling, the two ages, a broken
resource. The traces go after the combinations no plan thinks of — every legal ordering of
take and give over one to four seats, drawn from a fixed seed, twelve moves each, with one
ask past the ceiling so that a refusal is part of the recording. They carry no clock, so
they are the same on every run and on every machine.

Both references are configured to the policy this package holds by default: a hard ceiling
that blocks rather than overflows, last-in-first-out reuse, and one age limit each — the
first retires by lifetime, the second by idle time. Three differences are deliberate:

- A broken resource. SQLAlchemy marks a discarded connection for replacement at the next
  borrow instead of taking it off its books, so what it hands out next, and how many it says
  are idle at that instant, are its own bookkeeping rather than the decision. The traces that
  drop one are therefore compared against node-generic-pool, which discards at once and
  agrees with this package; SQLAlchemy still runs the four plans, the broken-resource one
  among them, and agrees on those.
- A ceiling on idle resources. Neither reference has one, so it is covered by unit tests.

The steps and the recordings are in `scripts/reference/` and
`src/reference_vectors_wbtest.mbt`, and CI runs the references again and fails when the
recording no longer matches what they answer.

## Cooperative async pool (`moonpool/async`)

For coroutine runtimes (`native`, `wasm`, `js`), `moonbitstack/moonpool/async` wraps `Pool` with FIFO waiter wakeups, optional health checks, and `ErrorClass`-aware eviction (`Broken` discards, `Refused`/`Exceeded` returns):

```moonbit
async fn run_with_pool(pool : @async.AsyncPool[Int]) -> Int {
  pool.with_resource(conn => conn + 1)
}
```

## One owner

A `Pool` holds mutable state and no lock: it belongs to one task. Several tasks sharing one
pool take it under a mutex — `@async.Mutex` — and everything a task does with an answer
(`made`, `give`, `drop`) happens inside that same lock. Nothing here assumes another
thread, so nothing has to be made safe twice: the lock above is the only one.

## Install

```bash
moon add moonbitstack/moonpool
```

## See it run

```bash
moon run src/examples/sim
```

A synthetic client drives a real pool for twenty-four seconds and prints one row a second:
how many lanes were lent, how many sat idle, and how many callers had to wait.

The same engine, compiled to JavaScript, runs the
[simulator](https://moonbitstack.github.io/moonpool/sim.html) — the chart, the boards and the
refusal line are the pool's own answers, not a mock.

## Conformance

Pool counter invariants (`live == idle + busy`, bounded capacity) are formally proved with `moon prove src/laws` in the `conformance` CI job, and behavior is differentially verified against Python/Node reference pools (`scripts/gen_reference_vectors.py`).

## Licence

Apache-2.0. See [LICENSE](LICENSE).
