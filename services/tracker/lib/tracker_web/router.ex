defmodule TrackerWeb.Router do
  use TrackerWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api/v1", TrackerWeb do
    pipe_through :api

    get "/health", HealthController, :index
  end
end
