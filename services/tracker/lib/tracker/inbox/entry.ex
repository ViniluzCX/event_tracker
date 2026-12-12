defmodule Tracker.Inbox.Entry do
  @moduledoc """
  A row of `events_inbox`: an event the tracker accepted, waiting to be stored.

  `received` -> `stored` once the event-store confirms; `failed` after a permanent
  error; `dead` when the retries run out.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses [:received, :stored, :failed, :dead]

  schema "events_inbox" do
    field :source, :string
    field :event_id, :string
    field :payload, :map
    field :payload_hash, :string
    field :received_at, :utc_datetime_usec
    field :status, Ecto.Enum, values: @statuses, default: :received
    field :attempts, :integer, default: 0
    field :last_error, :map
    field :stored_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def statuses, do: @statuses

  @doc """
  Changeset for a new row. It always starts `received`: status, attempts and
  stored_at are not cast, so callers cannot create an entry in another state.
  """
  def changeset(entry \\ %__MODULE__{}, attrs) do
    entry
    |> cast(attrs, [:source, :event_id, :payload, :payload_hash, :received_at])
    |> validate_required([:source, :event_id, :payload, :payload_hash, :received_at])
    |> unique_constraint([:source, :event_id], name: :events_inbox_source_event_id_index)
  end
end
