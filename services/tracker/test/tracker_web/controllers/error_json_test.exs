defmodule TrackerWeb.ErrorJSONTest do
  use TrackerWeb.ConnCase, async: true

  alias TrackerWeb.ErrorJSON

  defp error_of(template, reason \\ nil) do
    %{error: %{code: code, message: message, details: details}} =
      ErrorJSON.render(template, %{reason: reason})

    {code, message, details}
  end

  test "every error has the same shape: code, message and details" do
    for template <- [
          "400.json",
          "404.json",
          "406.json",
          "413.json",
          "415.json",
          "500.json",
          "503.json"
        ] do
      assert %{error: %{code: code, message: message, details: %{}}} =
               ErrorJSON.render(template, %{})

      assert code =~ ~r/\A[a-z_]+\z/
      assert message != ""
    end
  end

  test "each status has its own code" do
    assert {"not_found", _, _} = error_of("404.json")
    assert {"not_acceptable", _, _} = error_of("406.json")
    assert {"payload_too_large", _, _} = error_of("413.json")
    assert {"unsupported_media_type", _, _} = error_of("415.json")
    assert {"service_unavailable", _, _} = error_of("503.json")
    assert {"internal_error", _, _} = error_of("500.json")
  end

  test "a 400 says whether the JSON was malformed" do
    assert {"invalid_json", _, _} = error_of("400.json", %Plug.Parsers.ParseError{})
    assert {"bad_request", _, _} = error_of("400.json", %RuntimeError{message: "x"})
  end

  test "an unknown status falls back to an internal error" do
    assert {"internal_error", _, _} = error_of("418.json")
    assert {"internal_error", _, _} = error_of("whatever")
  end

  test "nothing from the exception is repeated in the message" do
    reason = %RuntimeError{message: "password=hunter2 /etc/secret"}

    for template <- ["400.json", "404.json", "500.json", "503.json"] do
      {_code, message, _details} = error_of(template, reason)
      refute message =~ "hunter2"
      refute message =~ "secret"
    end
  end

  test "a lost database connection is a 503" do
    assert Plug.Exception.status(%DBConnection.ConnectionError{message: "down"}) == 503
  end
end
