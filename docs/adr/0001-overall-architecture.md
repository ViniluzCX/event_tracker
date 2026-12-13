# ADR 0001: Overall architecture of the Event Tracker

- **Status:** accepted
- **Reading note:** this document is self-contained. It does not depend on any file outside the repository.

## Context

The Event Tracker receives events from other systems, acknowledges them only once they are safely recorded, stores them as immutable facts, and lets clients query the history and timeline of each entity.

Project goals: explore functional programming, asynchronous processing, event-driven architecture and temporal persistence, using Elixir, Clojure and Datomic.

## Decision

Two independent services communicating over HTTP/JSON:

```
Client → tracker (Phoenix) → 202
              │  Postgres: inbox + Oban job (same transaction)
              ↓
          Oban worker → event-store (Clojure, internal HTTP) → Datomic Local
```

| Component | Responsibility |
|---|---|
| `tracker` (Elixir/Phoenix) | Public API, API key authentication, ingestion contract validation, inbox, Oban, retries, operational state, monitoring, query proxy |
| `event-store` (Clojure) | Event model: Datomic schema, event → transaction translation, Datalog queries, timeline, pagination. Validates only the internal contract |
| Datomic Local | Immutable facts, history and temporal queries |
| PostgreSQL | Operational state: inbox, Oban jobs, API keys |

Rule to avoid duplicated responsibility: the `tracker` decides whether an event is **acceptable**; the `event-store` decides **how it is represented and queried**.

## Structural decisions

1. **Inbox + Outbox in Postgres.** The inbox row and the Oban job are inserted in the same transaction, and `202` is sent only after the commit. This prevents an accepted event from having no job. A periodic reconciler re-enqueues `received` rows that have no live job (states `available`, `scheduled`, `executing`, `retryable`).
2. **Idempotency in three layers:** a unique index on `(source, event_id)` in Postgres; at-least-once delivery from Oban; `:event/key` as a `unique identity` in Datomic. Retrying is always safe.
3. **Three time references:** `occurred-at` (client), `received-at` (generated once by the tracker) and `tx-instant` (Datomic).
4. **`payload_hash` computed only in Elixir:** SHA-256 over canonical JSON (keys sorted recursively, arrays kept in order, numbers normalized after schema validation). Clojure treats it as opaque text.
5. **Atomic protection in Datomic:** a lookup before writing, plus protection inside the transaction (`:db/cas` or a transaction function), so two concurrent PUTs with different hashes never overwrite an existing event.
6. **`properties` as opaque JSON** in the MVP; filtering by properties comes later.
7. **Datomic Local in the MVP,** using only the Client API to ease a later move to Datomic Pro.
8. **ULID identifiers;** API key authentication per source (the `source` comes from the key).
9. **Reads right after a `202`:** if the `event-store` cannot find the event, the `tracker` checks the inbox and reports `received`, `failed` or `dead`, without `stored_at`.

## Internal contract

`/internal/v1/...`, `Authorization: Bearer` token, `X-Request-Id`, errors as `{"error":{"code","message","details"}}`. Specification in `contracts/internal-v1.yaml`.

How responses map to Oban: 200/201 → `stored`; 409/422 and other 4xx → `failed` (job cancelled); 401/403/408/429, 5xx, redirects, timeouts and connection errors → retry with backoff, and `dead` when the attempts run out.

## Consequences

- More reliability and testability, at the cost of two applications and an extra table (the inbox).
- Datomic Local does not scale horizontally and is not the official production path; accepted for the MVP.
- Loss of Postgres itself is not covered by the application (it depends on backups and `synchronous_commit`).

## Out of scope for the MVP

Rate limiting, batch ingestion, entity state projection, replay, filtering by properties and a dashboard.

**Status update.** Three of these were built after the MVP and have their own decision records:
rate limiting ([ADR 0005](0005-rate-limiting.md)), the entity state, computed on read
([ADR 0004](0004-time-axes-and-entity-state.md)), and the metrics and a Grafana dashboard. Batch ingestion,
replay and filtering by properties are still not built.
