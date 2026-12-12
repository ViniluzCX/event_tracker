defmodule Tracker.Accounts.ApiKey.Get do
  @moduledoc false
  alias Tracker.Accounts.ApiKey
  alias Tracker.Repo

  def call(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        fetch_by_id(uuid)

      :error ->
        {:error, :not_found}
    end
  end

  defp fetch_by_id(uuid) do
    case Repo.get(ApiKey, uuid) do
      %ApiKey{} = api_key ->
        {:ok, api_key}

      nil ->
        {:error, :not_found}
    end
  end
end
