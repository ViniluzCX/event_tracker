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
