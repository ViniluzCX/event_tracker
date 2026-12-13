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
    # After the key: the query string is only read for a client that has one.
    plug :fetch_query_params
  end

  pipeline :json_body do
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

      get "/events", EventController, :index
      get "/events/:id", EventController, :show
      get "/entities/:type/:id/timeline", TimelineController, :show

      scope "/" do
        pipe_through :json_body

        post "/events", EventController, :create
      end
    end
  end
end
