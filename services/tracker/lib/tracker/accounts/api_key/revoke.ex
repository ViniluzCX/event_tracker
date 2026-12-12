defmodule Tracker.Accounts.ApiKey.Revoke do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Accounts
  alias Tracker.Accounts.ApiKey
  alias Tracker.Repo

  def call(id) do
    case Accounts.get_api_key(id) do
      {:ok, %ApiKey{revoked_at: nil} = api_key} ->
         revoke_if_still_active(api_key)
         
      {:ok, %ApiKey{} = already_revoked} ->
        {:ok, already_revoked}
      {:error, :not_found} = not_found -> not_found
    end
  end

  # Conditional, so two concurrent revocations cannot overwrite the first timestamp.
  defp revoke_if_still_active(%ApiKey{id: id}) do
    now = DateTime.utc_now()

    from(k in ApiKey, where: k.id == ^id and is_nil(k.revoked_at))
    |> Repo.update_all(set: [revoked_at: now, updated_at: now])

    Accounts.get_api_key(id)
  end
end
