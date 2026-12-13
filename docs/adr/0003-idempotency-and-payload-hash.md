# ADR 0003: Idempotency and the canonical payload hash

- **Status:** accepted
- **Reading note:** self-contained. Builds on ADR 0002 (at-least-once delivery).

## Context

Clients retry, the worker delivers more than once, and the same event can reach the system through
two paths at the same time. Events are meant to be **immutable facts**, so three situations need
distinct, predictable answers: the same event again (harmless), a different event under an id
already used (an error, never an overwrite), and two requests racing.

## Decision

**An event is identified by `(source, id)`, and its content by a hash.**

- `source` always comes from the API key, never from the request. If the body names a `source`, it
  must equal the key's, or the answer is `403`.
- `id` is a ULID. It is optional: without it the server generates one from the event's own
  timestamp and says so in the response (`id_generated: true`). A repeated request without an `id`
  is a new event, so clients who retry should send their own `id`.
- `payload_hash` is `sha256` of the **canonical JSON of the normalized event**
  (`id`, `event`, `source`, `entity`, `timestamp` converted to UTC, `properties`, `metadata`). The
  same event written differently, with keys in another order, a `+hh:mm` offset instead of `Z`, or
  an omitted empty `properties`, gets the same hash.
- **Canonical JSON:** keys sorted recursively, array order kept, integers kept, integral floats
  below 2^53 written as integers, other floats written as Java's `Double.toString` (the event-store
  re-serializes numbers that way, and a size limit is measured on that serialization), `null` kept,
  Unicode forms not normalized, a repeated key keeping its last value.
- Answers: same key and same hash → `200` (safe retry, the body says where the event is now); same
  key and a different hash → `409 payload_conflict`; new key → `202`.
- Only the tracker computes the hash. The event-store stores it and compares it for equality.

### Two layers against races

A lookup before writing is not enough: two requests with different content can pass the lookup at
the same moment. So each store has an **atomic** guard that does not depend on the lookup:

- In Postgres, the unique index on `(source, event_id)` with `ON CONFLICT DO NOTHING`.
- In Datomic, a transaction function (`put-event-unless-key-exists`) that checks and writes inside
  the transactor, which runs transactions one at a time. The loser of a race gets `409`.

### Limits that are part of the contract

- The body is limited to 64 KB, enforced while it is read, so an oversized body is a `413` before
  any parsing.
- `properties` and `metadata` may each serialize to at most 4096 characters, counted in UTF-16 code
  units because that is how Datomic limits a string (an emoji counts as 2). The limit is checked on
  the stored serialization, and a longer value is a `422`, never a retryable error.

## Consequences

- Retries, duplicate deliveries and racing requests are all safe, and nothing is silently overwritten.
- Both services must agree on how numbers are written. The float format was checked once against
  the running event-store on 49 667 random doubles, and the tests in the repository pin known
  cases (such as integral floats and the `Double.toString` form). That comparison is not a test that runs
  with the suite.
- Changing the canonical form changes every future hash, and a stored event would then look like a
  conflict with itself. The rules are therefore part of the contract and covered by tests.
- A client that retries without its own `id` creates duplicates. The `202` response makes the
  generated `id` explicit so that the client can see it.

## Alternatives considered

- **Hash the raw request bytes.** Key order or whitespace would turn an identical retry into a conflict.
- **Compare field by field.** More code, slower, and still racy without an atomic guard.
- **Last write wins.** Loses immutability, the property the temporal queries rely on.
