defmodule TrackerWeb.Router do
  use TrackerWeb, :router

  # The largest request body accepted. It is enforced while the body is being read,
  # before anything is decoded, so an oversized body is never parsed.
  @max_body_bytes 65_536

  pipeline :api do
    plug :accepts, ["json"]
  end

  # The key is checked first: nothing is read from a client without a valid key.
  pipeline :authenticated do
    plug TrackerWeb.Plugs.RequireApiKey
  end

  # The order matters. The limit comes before the query string or the body is read, so a
  # service that is over its limit makes the tracker do almost no work.
  pipeline :limited_reads do
    plug TrackerWeb.Plugs.RequireWithinRateLimit, :read
    plug :fetch_query_params
  end

  pipeline :limited_writes do
    plug TrackerWeb.Plugs.RequireWithinRateLimit, :write

    plug Plug.Parsers,
      parsers: [:json],
      pass: [],
      length: @max_body_bytes,
      json_decoder: Phoenix.json_library()
  end

  scope "/api/v1", TrackerWeb do
    pipe_through :api

    get "/health", HealthController, :index

    scope "/" do
      pipe_through :authenticated

      scope "/" do
        pipe_through :limited_reads

        get "/events", EventController, :index
        get "/events/:id", EventController, :show
        get "/entities/:type/:id/timeline", TimelineController, :show
        get "/entities/:type/:id/state", StateController, :show
      end

      scope "/" do
        pipe_through :limited_writes

        post "/events", EventController, :create
      end
    end
  end
end
