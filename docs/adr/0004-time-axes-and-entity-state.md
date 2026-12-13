# ADR 0004: Three instants, two time axes, and entity state computed on read

- **Status:** accepted
- **Reading note:** self-contained. Builds on ADR 0001 (Datomic stores immutable facts) and ADR 0002
  (an event can reach Datomic some time after it happened).

## Context

Datomic only knows **transaction time**, when a fact was recorded. A client reports when the event
**happened**, and an event can arrive late: it happened at 09:00 and reached the system at 11:00.
Two different questions follow, and a single timestamp cannot answer both:

- "What was the entity like at 10:07?" (about the world)
- "What did the system know by 10:30?" (about the system)

On top of that, the events of an entity carry free-form `properties`. The system does not know what
an entity means, yet clients want its current and past state.

## Decision

**Every event has three instants:**

| Instant | Set by | Meaning |
|---|---|---|
| `occurred_at` | the client | when it happened, in UTC (an offset in the request is converted) |
| `received_at` | the tracker, once | when the tracker accepted it |
| `stored_at` | Datomic | the transaction instant, when it became part of the history |

`stored_at - received_at` is the delivery lag, which the metrics report. The timeline is ordered by
`(occurred_at, key)`, where `key` is `source:id`, so events at the same instant have a fixed order.

**State is a generic fold, not configuration.** The state of an entity is its events' `properties`
merged in `(occurred_at, key)` order, the **last value of each key winning**:

- the merge is shallow (a nested object replaces the old one whole), `null` stays as a value, and
  `metadata` is ignored because it is context rather than state;
- instants are compared as instants, never as text (`...:00Z` sorts after `...:00.5Z` as a string);
- the function is pure and tested against every ordering of the same events.

**Two optional bounds, both inclusive (`<=`):**

- `at` filters `occurred_at`: the state up to and including that instant.
- `known_at` uses Datomic's `as-of` on `stored_at`: the state as the system knew it. A late event is
  absent at a `known_at` before it arrived, and present `at` the same instant once it has.

Together they answer "what did the system know by 10:30 about the state at 10:07?".

**State is worked out when asked, not materialized.** Each request reads the entity's events from
the calling service and folds them, with a limit of 10 000 events (more is a `422`, never a state
built from some of them). No events in range is a `404`, because there is no state to give.

## Consequences

- A late event changes the ordering, so a materialized projection would have to refold anyway.
  Computing on read gives `at` and `known_at` for free and needs no new consumer.
- The cost is proportional to the entity's number of events, hence the limit. If it matters, a
  materialized copy can sit behind the same API as a cache.
- `as-of` takes an instant with **millisecond** precision and several transactions can share a
  millisecond, so a `known_at` may leave out an event stored in the same millisecond as an earlier
  one. The contract says so, and a client can pass an event's own `stored_at`.
- Datomic Local refuses an `as-of` instant after its last transaction, reporting it as
  `unavailable`, which the service treats as a retryable failure. `known_at` in the future
  would then be a `503` that never resolves, so that case answers with the database as it is.
- The generic rule cannot express domain logic (for example "a refund subtracts"). Declarative
  rules per event type would be a separate decision.

## Alternatives considered

- **Materialize the state on every write.** Needs a consumer, and late events force a recomputation.
- **Per-type reducers.** Powerful, but it is a configuration system and a second contract to maintain.
- **A single time axis.** Cannot tell a late event from a missing one.
