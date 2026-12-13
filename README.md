# Event Tracker

A platform for ingesting, processing, storing and querying events, built with **Elixir/Phoenix**, **Clojure** and **Datomic**.

> Portfolio project under development. Work lives on the `develop` branch and reaches `main` through Pull Requests.

## Overview

- `tracker` (Elixir/Phoenix): public API, validation, inbox and asynchronous processing with Oban.
- `event-store` (Clojure): event model, transactions and Datalog queries on Datomic.
- PostgreSQL: operational state (inbox, jobs, API keys).

The architecture and its decisions are documented in `docs/adr/` (available from `develop`).

## Running it

Everything runs in containers. The only requirement is Docker (or OrbStack).

```bash
make up        # build and start postgres, event-store and tracker
make smoke     # check that every service answers
make test      # run both test suites inside containers
make logs      # follow the logs
make down      # stop the stack
make clean     # stop and delete volumes (data is lost)
```

`make up` creates `.env` from `.env.example` on first use. The values in the example are for
local development only; `.env` is ignored by git.

| Service | Reachable at | Notes |
|---|---|---|
| tracker | http://localhost:4000/api/v1/health | The only service published to the host |
| event-store | `http://event-store:3000` (Compose network only) | Internal API, see `contracts/internal-v1.yaml` |
| postgres | `localhost:5432` | Bound to 127.0.0.1 |

The `tracker` source is mounted into its container, so code changes reload automatically.

## API keys

Events are sent with an API key, and the key decides the event's `source`.

```bash
docker compose exec tracker mix tracker.gen_api_key payment-service   # prints the key once
docker compose exec tracker mix tracker.revoke_api_key <id>           # stops it working
```

Send it as `Authorization: Bearer etk_...`. Only a SHA-256 of the key is stored, so a lost
key cannot be recovered: revoke it and create another.

The full public API is described in [`contracts/public-v1.yaml`](contracts/public-v1.yaml) (OpenAPI 3.1):
every endpoint, its error codes, and the rate limit headers.

## Sending an event

```bash
curl -X POST http://localhost:4000/api/v1/events \
  -H "Authorization: Bearer etk_..." \
  -H "Content-Type: application/json" \
  -d '{
    "id": "01J9Z3K8M2Q4R6T8V0WXYZ1234",
    "event": "payment.completed",
    "entity": {"type": "payment", "id": "payment-123"},
    "timestamp": "2026-12-12T10:30:00-03:00",
    "properties": {"amount": 15000, "currency": "BRL"}
  }'
```

`id` is optional (a ULID). Without it the server generates one, tells you in the response
(`"id_generated": true`), and a repeated request is a new event: send your own `id` to make
retries safe. `timestamp` needs an explicit UTC offset. `source` comes from your key.

| Status | Meaning |
|---|---|
| 202 | Accepted: stored and queued. The body has the event `id`, its `status` and `received_at` |
| 200 | Already received with the same content (a safe retry); `status` is where it is now |
| 400 / 415 | The body is not valid JSON / not `application/json` |
| 401 | Missing, invalid or revoked API key |
| 403 | The `source` in the body is not the key's source |
| 409 | The same `id` was already received with different content |
| 413 | The body is larger than 64 KB |
| 422 | The event does not match the contract; every problem is listed under `error.details.fields` |
| 503 | The database is unavailable: retry later |

Every error looks like `{"error": {"code": "...", "message": "...", "details": {}}}`, and every
response carries an `X-Request-Id`.

## What happens after a 202

The event is in the inbox and a background job delivers it to the event-store (Datomic). The
inbox row goes from `received` to `stored`. If the event-store is down the job retries with
backoff (10 attempts) and the event waits: nothing is lost. A row ends as `failed` when the
event-store refuses the event for good (conflict, invalid) and as `dead` when the attempts run
out.

## Reading events back

Every read needs the same API key, and a key reads **only its own service's events**.
Asking for another `source` is a `403`, not an empty answer.

```bash
# One event, wherever it is
curl -H "Authorization: Bearer $KEY" http://localhost:4000/api/v1/events/01J9Z3K8M2Q4R6T8V0WXYZ1234

# Your events, newest first, 50 per page
curl -H "Authorization: Bearer $KEY" "http://localhost:4000/api/v1/events?type=payment.completed&limit=20"

# The history of one entity, oldest first
curl -H "Authorization: Bearer $KEY" http://localhost:4000/api/v1/entities/payment/payment-123/timeline
```

**One event** (`GET /api/v1/events/:id`) always answers `200` when the tracker knows the
event, and `status` says where it is:

| `status` | Meaning | Extra fields |
|---|---|---|
| `stored` | In the event-store. The whole record. | |
| `received` | Accepted, delivery pending or being retried. | `stored_at: null` |
| `failed` | The event-store refused it for good. | `last_error` |
| `dead` | The retries ran out. | `last_error` |

`404` means neither the event-store nor the inbox has it.

**Lists** (`/events`, `/entities/:type/:id/timeline`) take `from` (inclusive), `to`
(exclusive), `limit` (1 to 200, default 50), `order` (`asc` or `desc`) and `cursor`;
`/events` also takes `type`. They answer `{"items": [...], "next_cursor": "..."}`; pass
`next_cursor` back as `cursor` for the next page, and treat it as opaque. It is `null` on
the last page. A bad parameter is a `422` naming each field. If the event-store cannot
answer, the tracker says `503` and nothing about why.

To look at what Datomic holds directly, `make up-inspect` publishes the event-store on
`127.0.0.1:3000` (internal token required).

## Logs and metrics

**Logs.** In Compose each log line is one JSON object (`time`, `level`, `service`,
`message`, and `request_id` or `inbox_id` when known). The same `request_id` appears in
the tracker and in the event-store for one delivery, so a request can be followed across
both. Event data is not logged: Compose runs at `LOG_LEVEL=info`. Outside Compose logs are
text; set `LOG_FORMAT=json` and `LOG_LEVEL` to change that.

**Metrics.** The tracker serves them in the Prometheus format on port 9568, which is **not**
published to your machine: only services on the Compose network can read it.

| Metric | Meaning |
|---|---|
| `tracker_inbox_status_count{status}` | events `received` (waiting), `failed` and `dead` |
| `tracker_inbox_oldest_received_age_seconds` | age of the oldest event still waiting |
| `tracker_delivery_lag_seconds` | histogram: time from received to stored |
| `tracker_delivery_result_total{result}` | delivery attempts: `stored`, `retry`, `failed`, `dead` |
| `tracker_http_request_duration_seconds{route,method,status}` | latency by route template |
| `tracker_http_response_total{status}` | responses by status |

Labels come from small fixed sets, never from a source, an event id or a path.

**Dashboard.** `make up-observability` also starts Prometheus (<http://localhost:9090>) and
Grafana (<http://localhost:3001>, user `admin`, password `GRAFANA_ADMIN_PASSWORD` from
`.env`, `grafana_dev` by default). The *Event Tracker* dashboard is already there. Both
listen on this machine only. `make up` does not start them, and `make down` stops them.

What to watch: **Failed** and **Dead** should be 0, and **Oldest received event** should
stay near 0. If it grows, deliveries are stuck: check the event-store, or run
`mix tracker.requeue_stuck_events`.

## Rate limit

Each service (`source`) has two buckets: **writes** (`POST /events`) and **reads** (the
GETs). A bucket holds a burst and refills at a steady rate, so short bursts are fine and a
service that keeps calling too fast is held back. Defaults:

| | per second | burst |
|---|---|---|
| writes | 50 | 100 |
| reads | 10 | 20 |

Set `RATE_LIMIT_WRITE_PER_SECOND`, `RATE_LIMIT_WRITE_BURST`, `RATE_LIMIT_READ_PER_SECOND`
and `RATE_LIMIT_READ_BURST` in `.env` to change them, or `RATE_LIMIT_ENABLED=false` to turn it
off. A bad value stops the application at start.

Every answer carries `X-RateLimit-Limit` (the burst) and `X-RateLimit-Remaining`. Over the
limit the answer is `429` with `Retry-After` (seconds):

```json
{"error": {"code": "rate_limited", "message": "too many requests, retry later",
           "details": {"retry_after_seconds": 1}}}
```

A refused request was not recorded, so sending it again later is safe. Requests that end in
an error (`422`, `409`...) still count. A request without a valid key is a `401` and uses no
bucket. The limit is checked before the body is read.

The buckets live in the memory of one node. With several nodes each would allow the full
rate, and a restart empties them.

## The state of an entity

```bash
# What the entity looks like now
curl -H "Authorization: Bearer $KEY" http://localhost:4000/api/v1/entities/payment/payment-123/state

# What it looked like at 10:07 (by when things happened)
curl -H "Authorization: Bearer $KEY" "http://localhost:4000/api/v1/entities/payment/payment-123/state?at=2026-12-12T10:07:00Z"

# What the system knew by 10:30 (by when events arrived)
curl -H "Authorization: Bearer $KEY" "http://localhost:4000/api/v1/entities/payment/payment-123/state?known_at=2026-12-12T10:30:00Z"
```

The system does not know what your entities mean, so the rule is generic: the `properties` of
the entity's events are merged **in the order they happened**, and the **last value of each key
wins**. Send what changed or the whole state in each event, either works.

```
10:00 payment.created     {amount: 15000, currency: BRL, status: pending}
10:05 payment.processing  {status: processing}
10:10 payment.completed   {status: completed, method: pix}
  -> {amount: 15000, currency: BRL, status: completed, method: pix}
```

- The merge is shallow (a nested object is replaced whole), `null` is kept as a value, and only
  `properties` count, not `metadata`.
- Events at the same instant always apply in the same order (the event's key breaks the tie), so
  the same events give the same state.
- **`at`** and **`known_at`** are both **inclusive** (`<=`) and optional. `at` filters by when
  the event happened (`occurred_at`); `known_at` by when it was stored (`stored_at`). A late event
  (it happened at 09:00 and arrived at 11:00) is not in the state at a `known_at` of 10:30, but it
  is in the state `at` 10:30 once it has arrived. `known_at` is precise to the millisecond.
- Only your service's events count. No events in range is a `404` (there is no state to give), more
  than 10 000 events is a `422 too_many_events`. The state is worked out on each request.
