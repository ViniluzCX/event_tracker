# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :tracker,
  ecto_repos: [Tracker.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :tracker, Oban,
  repo: Tracker.Repo,
  queues: [ingestion: 10, maintenance: 1],
  plugins: [
    # Completed, cancelled and discarded jobs are kept for a week. The inbox holds the
    # permanent record of every event, so the jobs themselves can go.
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
    # Gives back jobs that were running when a node died.
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    # Every 5 minutes: queue again the events whose delivery job was lost.
    {Oban.Plugins.Cron, crontab: [{"*/5 * * * *", Tracker.Workers.RequeueStuckEvents}]}
  ]

config :tracker, TrackerWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: TrackerWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Tracker.PubSub,
  live_view: [signing_salt: "jCqu6nuL"]

# The metrics are served on their own port, which is not published outside the Compose
# network. It binds to loopback unless PHX_BIND_ALL says the container may listen widely.
config :tracker, Tracker.Metrics,
  port: 9568,
  ip: {127, 0, 0, 1}

# How fast one service may call the API (see Tracker.RateLimit). Per second, and the burst
# a bucket can hold. Overridden by environment variables in runtime.exs.
config :tracker, Tracker.RateLimit,
  enabled: true,
  write: [per_second: 50, burst: 100],
  read: [per_second: 10, burst: 20]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
