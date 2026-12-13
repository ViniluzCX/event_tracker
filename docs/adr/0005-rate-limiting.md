# ADR 0005: Rate limiting per service with an atomic bucket in ETS

- **Status:** accepted
- **Reading note:** self-contained.

## Context

Every call needs an API key that belongs to one service (its `source`). A service with a bug, such
as a retry loop with no backoff, can flood the inbox. The API needs a limit that is cheap on the
request path, predictable for clients, and does not add infrastructure to run.

## Decision

- **Who is limited:** the `source` of the key, not the key itself, so creating another key for the
  same service gives no extra capacity. Two buckets per source: **writes** (`POST /events`) and
  **reads** (the `GET`s), so one cannot starve the other. Reads cost more (the event-store pages in
  memory), so their bucket is smaller.
- **Algorithm:** a token bucket, implemented as the generic cell rate algorithm: **one number per
  bucket**, the instant when its debt reaches zero. A request moves it forward by one interval and
  is allowed while it stays within `burst` intervals of now. A burst is accepted and the steady rate
  is enforced, without the double-rate effect at the edge of a fixed window.
- **No locks:** the number lives in an ETS table and is updated with a compare-and-swap
  (`:ets.select_replace`); a request retries if another one changed the bucket first. The monotonic
  clock is used. A small process only owns the table and sweeps buckets that are full again.
- **Defaults** (configurable by environment variable, validated at startup): writes 50 per second with
  a burst of 100, reads 10 per second with a burst of 20.
- **Order in the pipeline:** API key, then the limit, then the query string or body. A refused
  request is a `429` even if its body is malformed or too large, because the body is never read.
- **Contract:** `429 rate_limited` in the standard error shape, with `Retry-After` in whole seconds
  (rounded up, never zero). Every authenticated response carries `X-RateLimit-Limit` and
  `X-RateLimit-Remaining`. A refused request records nothing, so repeating it is safe. Requests
  that end in an error (`409`, `422`) still use a token, because a loop that keeps failing is the
  case being contained. A refused request does not use one, so hammering does not extend the wait.
- **Metric:** `tracker_rate_limit_rejected_total`, labelled only by `write` or `read`, never by
  source, because a label per service would grow with the number of services.

## Consequences

- The limit adds one ETS lookup and, normally, one compare-and-swap to a request. A test with 1 000
  simultaneous requests for one bucket admits exactly the burst.
- **The state lives in the memory of one node.** With N nodes each allows the full rate, so the
  effective limit is N times larger, and a restart empties the buckets. That is acceptable for a
  single-node deployment. Beyond one node the counter would move to Redis or Postgres, or requests
  would be routed by source to one node.
- **Requests without a valid key are not limited**, because the limiter needs an identity. Each
  one still costs a database lookup, so a flood of guesses at keys is not contained by this ADR. It
  would need a limit per client address, which depends on how the service is deployed (the real
  address behind a proxy) and is left as a separate decision.

## Alternatives considered

- **A fixed window counter.** Simpler, but allows twice the rate across a window boundary.
- **Redis.** The right answer for several nodes, but one more service to run before it is needed.
- **A rate-limit library in the request path.** The state and the clock are the part that must be
  correct, and the algorithm is a few lines, so it is clearer to own and to test.
