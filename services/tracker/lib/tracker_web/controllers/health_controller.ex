defmodule TrackerWeb.HealthController do
  @moduledoc """
  Public health check. For now it only says the process is up (liveness);
  the database check will come with the inbox.
  """
  use TrackerWeb, :controller

  def index(conn, _params) do
    json(conn, %{status: "ok", service: "tracker"})
  end
end
