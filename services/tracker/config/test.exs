import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
#
# Credentials come from the environment (same names as .env.example). The
# defaults are local development values only.
config :tracker, Tracker.Repo,
  username: System.get_env("POSTGRES_USER", "tracker"),
  password: System.get_env("POSTGRES_PASSWORD", "tracker_dev"),
  hostname: System.get_env("POSTGRES_HOST", "localhost"),
  port: String.to_integer(System.get_env("POSTGRES_PORT", "5432")),
  database: "tracker_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# Jobs are inserted into the database but never run by Oban itself.
config :tracker, Oban, testing: :manual

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :tracker, TrackerWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  # FAKE value, for tests only.
  secret_key_base: String.duplicate("test-only-not-a-secret-", 4),
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# The event-store is replaced by Req.Test stubs: no network in the tests.
config :tracker, :event_store,
  url: "http://event-store.test",
  token: "test-internal-token",
  req_options: [plug: {Req.Test, Tracker.EventStore}]

# No metrics port and no background reading of the database in tests: they would collide
# between runs and bypass the SQL sandbox.
config :tracker, Tracker.Metrics, server: false, inbox_poll: false

# Off by default in tests: they all call as the same service and would share one bucket.
# The tests of the limiter and of its plug switch it on for themselves.
config :tracker, Tracker.RateLimit, enabled: false
