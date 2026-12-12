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
