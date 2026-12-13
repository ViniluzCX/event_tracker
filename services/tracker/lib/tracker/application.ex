defmodule Tracker.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        TrackerWeb.Telemetry,
        Tracker.RateLimit.Sweeper,
        Tracker.Repo,
        {Oban, Application.fetch_env!(:tracker, Oban)}
      ] ++
        Tracker.Metrics.child_specs() ++
        [
          {DNSCluster, query: Application.get_env(:tracker, :dns_cluster_query) || :ignore},
          {Phoenix.PubSub, name: Tracker.PubSub},
          # Start a worker by calling: Tracker.Worker.start_link(arg)
          # {Tracker.Worker, arg},
          # Start to serve requests, typically the last entry
          TrackerWeb.Endpoint
        ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Tracker.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TrackerWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
