defmodule Tracker.Accounts.ApiKey.Revoke do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Accounts.ApiKey
  alias Tracker.Repo

  def call(id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %ApiKey{} <- Repo.get(ApiKey, uuid) do
      now = DateTime.utc_now()

      # Conditional, so two concurrent revocations cannot overwrite the first timestamp.
      from(k in ApiKey, where: k.id == ^uuid and is_nil(k.revoked_at))
      |> Repo.update_all(set: [revoked_at: now, updated_at: now])

      {:ok, Repo.get!(ApiKey, uuid)}
    else
      _ -> {:error, :not_found}
    end
  end
end
