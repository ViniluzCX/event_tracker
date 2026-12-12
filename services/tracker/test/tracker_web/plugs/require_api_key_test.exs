defmodule TrackerWeb.Plugs.RequireApiKeyTest do
  use TrackerWeb.ConnCase, async: true

  import ExUnit.CaptureLog

  alias Tracker.Accounts
  alias TrackerWeb.Plugs.RequireApiKey

  defp call_plug(conn), do: RequireApiKey.call(conn, RequireApiKey.init([]))

  defp put_authorization_header(conn, value), do: put_req_header(conn, "authorization", value)

  defp create_key_for_source(source \\ "payment-service") do
    {:ok, api_key, key} = Accounts.create_api_key(source)
    {api_key, key}
  end

  describe "a valid key" do
    test "lets the request through and assigns the source", %{conn: conn} do
      {api_key, key} = create_key_for_source("payment-service")

      conn = conn |> put_authorization_header("Bearer " <> key) |> call_plug()

      refute conn.halted
      assert conn.assigns.source == "payment-service"
      assert conn.assigns.api_key.id == api_key.id
      assert conn.state == :unset
    end

    test "the source is the key's, so two keys act as two sources", %{conn: conn} do
      {_, payments} = create_key_for_source("payment-service")
      {_, users} = create_key_for_source("user-service")

      assert (conn
              |> put_authorization_header("Bearer " <> payments)
              |> call_plug()).assigns.source ==
               "payment-service"

      assert (conn |> put_authorization_header("Bearer " <> users) |> call_plug()).assigns.source ==
               "user-service"
    end

    test "the scheme is case-insensitive and extra spaces are fine", %{conn: conn} do
      {_, key} = create_key_for_source()

      for header <- ["bearer " <> key, "BEARER " <> key, "Bearer   " <> key] do
        refute (conn |> put_authorization_header(header) |> call_plug()).halted, header
      end
    end
  end

  describe "anything else is a 401" do
    setup do
      {api_key, key} = create_key_for_source()
      {:ok, _} = Accounts.revoke_api_key(api_key.id)
      {_, active} = create_key_for_source()
      unknown = "etk_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      %{revoked: key, active: active, unknown: unknown}
    end

    test "no header", %{conn: conn} do
      assert_unauthorized(call_plug(conn))
    end

    test "every kind of bad credential", %{
      conn: conn,
      revoked: revoked,
      active: active,
      unknown: unknown
    } do
      for header <- [
            "",
            "Bearer",
            "Bearer ",
            "Basic " <> active,
            "Token " <> active,
            active,
            "Bearer " <> unknown,
            "Bearer " <> revoked,
            "Bearer " <> active <> " extra",
            "Bearer " <> active <> "\n",
            "Bearer etk_short",
            "Bearer " <> String.duplicate("a", 100_000)
          ] do
        assert_unauthorized(conn |> put_authorization_header(header) |> call_plug(), header)
      end
    end

    test "two Authorization headers are refused even if one is valid", %{
      conn: conn,
      active: active
    } do
      conn = %{
        conn
        | req_headers: [
            {"authorization", "Bearer " <> active},
            {"authorization", "Bearer " <> active}
          ]
      }

      assert_unauthorized(call_plug(conn))
    end

    test "the answer is identical whatever the reason", %{
      conn: conn,
      revoked: revoked,
      unknown: unknown
    } do
      bodies =
        for header <- [nil, "Bearer " <> revoked, "Bearer " <> unknown, "Bearer nope", "Basic x"] do
          conn = if header, do: put_authorization_header(conn, header), else: conn
          resp = call_plug(conn)
          {resp.status, resp.resp_body, get_resp_header(resp, "www-authenticate")}
        end

      assert length(Enum.uniq(bodies)) == 1
    end

    test "the body has the API's error shape", %{conn: conn} do
      conn = call_plug(conn)

      assert json_response(conn, 401) == %{
               "error" => %{
                 "code" => "unauthorized",
                 "message" => "missing or invalid API key",
                 "details" => %{}
               }
             }

      assert get_resp_header(conn, "www-authenticate") == ["Bearer"]
      assert conn.halted
    end

    test "the submitted key is never echoed back or logged", %{conn: conn, unknown: unknown} do
      log =
        capture_log(fn ->
          send(
            self(),
            {:conn, conn |> put_authorization_header("Bearer " <> unknown) |> call_plug()}
          )
        end)

      assert_received {:conn, resp}
      refute resp.resp_body =~ unknown
      refute inspect(resp.resp_headers) =~ unknown
      refute log =~ unknown
    end
  end

  defp assert_unauthorized(conn, context \\ nil) do
    assert conn.halted, inspect(context)
    assert conn.status == 401, inspect(context)
    assert conn.state == :sent
    refute Map.has_key?(conn.assigns, :source)
    refute Map.has_key?(conn.assigns, :api_key)
  end
end
