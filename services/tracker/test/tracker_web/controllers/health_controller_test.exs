defmodule TrackerWeb.HealthControllerTest do
  use TrackerWeb.ConnCase, async: true

  test "GET /api/v1/health responde 200 com status ok", %{conn: conn} do
    conn = get(conn, ~p"/api/v1/health")

    assert json_response(conn, 200) == %{"status" => "ok", "service" => "tracker"}
  end

  test "rota inexistente não vaza detalhes internos", %{conn: conn} do
    conn = get(conn, "/api/v1/nao-existe")

    assert json_response(conn, 404) == %{"errors" => %{"detail" => "Not Found"}}
  end
end
