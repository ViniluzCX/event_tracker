defmodule TrackerWeb.HealthControllerTest do
  use TrackerWeb.ConnCase, async: true

  test "GET /api/v1/health returns 200 with status ok", %{conn: conn} do
    conn = get(conn, ~p"/api/v1/health")

    assert json_response(conn, 200) == %{"status" => "ok", "service" => "tracker"}
  end

  test "unknown route does not leak internal details", %{conn: conn} do
    conn = get(conn, "/api/v1/does-not-exist")

    assert json_response(conn, 404) == %{
             "error" => %{"code" => "not_found", "message" => "route not found", "details" => %{}}
           }
  end
end
