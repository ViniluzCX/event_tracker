defmodule Tracker.Inbox.Event.ListDead do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Inbox.Event
  alias Tracker.Repo

  @default_limit 1_000

  def call(opts) do
    Repo.all(
      from e in Event,
        where: e.status == :dead,
        order_by: [asc: e.received_at],
        limit: ^Keyword.get(opts, :limit, @default_limit)
    )
  end
end
