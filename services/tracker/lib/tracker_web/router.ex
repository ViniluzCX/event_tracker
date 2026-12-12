defmodule TrackerWeb.Router do
  use TrackerWeb, :router

  # The largest request body accepted. It is enforced while the body is being read,
  # before anything is decoded, so an oversized body is never parsed.
  @max_body_bytes 65_536

  pipeline :api do
    plug :accepts, ["json"]
  end

  # The key is checked first: nothing is read from a client without a valid key.
  pipeline :authenticated_json do
    plug TrackerWeb.Plugs.RequireApiKey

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
      pipe_through :authenticated_json

      post "/events", EventController, :create
    end
  end
end
