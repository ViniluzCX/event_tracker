defmodule TrackerWeb.HealthController do
  @moduledoc """
  Health check público. Por enquanto só indica que o processo está de pé
  (liveness); a verificação do banco entra quando houver inbox.
  """
  use TrackerWeb, :controller

  def index(conn, _params) do
    json(conn, %{status: "ok", service: "tracker"})
  end
end
