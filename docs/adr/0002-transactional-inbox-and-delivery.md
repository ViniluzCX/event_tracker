# ADR 0002: Transactional inbox and at-least-once delivery

- **Status:** accepted
- **Reading note:** self-contained. Builds on ADR 0001 (two services, Postgres for operational state, Datomic for events).

## Context

`POST /events` must answer `202` only when the event is safely recorded, but the event is stored
in Datomic by a separate service that can be down, slow or restarting. Writing to Postgres and to
Datomic cannot be one atomic operation. Whatever order the writes take, one of them can happen
without the other.

## Decision

**The `202` means "recorded in Postgres", and a background job makes it reach Datomic.**

1. In **one Postgres transaction** the tracker inserts the event into `events_inbox` and enqueues an
   Oban job (Oban uses the same database). Only after the commit does it answer `202`. An event
   that exists always has its job, and a failed transaction leaves nothing behind.
2. The inbox row is unique on `(source, event_id)` and written with `ON CONFLICT DO NOTHING`, so
   two identical requests racing each other produce one row and one job.
3. A worker delivers the event with `PUT /internal/v1/events/{source}/{id}`. That call is
   **idempotent** (same key and same payload hash answers `200`, a different hash answers `409`, see
   ADR 0003), so delivering twice is harmless and **at-least-once delivery is safe**.
4. A row moves through `received` → `stored`, or ends in `failed` (the event-store refused it for
   good: `409`, `422`, other `4xx`) or `dead` (10 attempts used up). Timeouts, `408`, `429`, `5xx`,
   transport errors and even a `401`/`403` from a wrong internal token are **retried**, because a
   configuration mistake is fixed by a redeploy and the event must not be lost meanwhile.
   `received_at` is generated once and sent on every attempt.
5. **Nothing accepted stays stuck.** A cron job every five minutes finds `received` events older
   than five minutes with **no active job** (`available`, `scheduled`, `executing`, `retryable`)
   and queues them again; events that already have a job are left alone so retries are not
   duplicated. `mix tracker.requeue_dead_events` revives `dead` events once the cause is fixed.
6. A client asking for an event that is not stored yet gets `200` with `status: received`,
   `failed` or `dead` (and why), not a `404`.

### Serializing "queue a job unless one is active"

Both the reconciler and the revive command must not queue a second job for an event. Oban's
`unique` option looked like the answer and was not: it is a best-effort advisory try-lock, and it
is skipped entirely in Oban's manual testing mode. In a concurrency test, 19 of 30 simultaneous
callers queued a job. The tracker instead locks the event's inbox row (`SELECT ... FOR UPDATE`)
and checks for an active job inside the same transaction; the same test then queues exactly one.

## Consequences

- No accepted event is lost, even with the event-store down for hours: the inbox absorbs it and the
  retries drain it. Verified by stopping the event-store during traffic.
- The system is **eventually consistent**: for a short time (or longer in an outage) an accepted
  event is in Postgres but not in Datomic. `GET /events/{id}` reports where it is, and lists show
  only stored events.
- Operating it means watching three states (`received` for too long, `failed`, `dead`); the
  metrics and the dashboard expose exactly those.
- Postgres carries a row per event as long as it is kept. Oban's pruner removes finished jobs
  after seven days; the inbox rows are the audit trail.

## Alternatives considered

- **Write to Datomic synchronously, answer after.** Simple, but the API is down whenever Datomic is,
  and a timeout leaves the client unsure whether the event was stored.
- **Write to both, from the request.** A dual write: a crash between the two leaves them disagreeing
  with nothing to repair it.
- **A message broker now.** Kafka (or similar) fits later, downstream of storing (an outbox publishing
  `event.stored`), once there are several independent consumers. It is not needed to make one
  delivery reliable, so it stays out of the MVP.
