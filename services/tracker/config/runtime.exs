import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/tracker start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :tracker, TrackerWeb.Endpoint, server: true
end

config :tracker, TrackerWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# debug logs every SQL statement with its parameters, which include event data. Compose
# sets info; the default stays debug for local work in a terminal.
case System.get_env("LOG_LEVEL") do
  nil ->
    :ok

  level when level in ~w(debug info warning error) ->
    config :logger, level: String.to_existing_atom(level)

  other ->
    raise "LOG_LEVEL must be debug, info, warning or error, got: #{inspect(other)}"
end

config :tracker, Tracker.Metrics,
  port: String.to_integer(System.get_env("METRICS_PORT", "9568")),
  ip: if(System.get_env("PHX_BIND_ALL") == "true", do: {0, 0, 0, 0}, else: {127, 0, 0, 1})

# How fast one service may call the API. Unset variables keep the defaults of config.exs.
# Not in tests, which switch the limiter on for themselves.
if config_env() != :test do
  whole_number = fn name ->
    case System.get_env(name) do
      nil ->
        nil

      text ->
        case Integer.parse(text) do
          {number, ""} when number >= 1 and number <= 1_000_000 ->
            number

          _invalid ->
            raise "#{name} must be a whole number from 1 to 1000000, got: #{inspect(text)}"
        end
    end
  end

  rate = fn per_second_name, burst_name ->
    [per_second: whole_number.(per_second_name), burst: whole_number.(burst_name)]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  rate_limit_enabled =
    case System.get_env("RATE_LIMIT_ENABLED", "true") do
      "true" -> true
      "false" -> false
      other -> raise "RATE_LIMIT_ENABLED must be true or false, got: #{inspect(other)}"
    end

  config :tracker, Tracker.RateLimit,
    enabled: rate_limit_enabled,
    write: rate.("RATE_LIMIT_WRITE_PER_SECOND", "RATE_LIMIT_WRITE_BURST"),
    read: rate.("RATE_LIMIT_READ_PER_SECOND", "RATE_LIMIT_READ_BURST")
end

# One JSON object per log line, for a log collector. Text stays the default, which reads
# better in a terminal; Compose turns JSON on.
if System.get_env("LOG_FORMAT") == "json" do
  config :logger, :default_handler, formatter: {Tracker.LogFormatter, []}
end

if config_env() == :prod do
  config :tracker, :event_store,
    url:
      System.get_env("EVENT_STORE_URL") ||
        raise("environment variable EVENT_STORE_URL is missing."),
    token:
      System.get_env("INTERNAL_TOKEN") ||
        raise("environment variable INTERNAL_TOKEN is missing.")

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :tracker, Tracker.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :tracker, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :tracker, TrackerWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :tracker, TrackerWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :tracker, TrackerWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
