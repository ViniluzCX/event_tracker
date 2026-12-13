defimpl Plug.Exception, for: DBConnection.ConnectionError do
  # The database cannot be reached or timed out: tell the client to try again later.
  def status(_exception), do: 503
  def actions(_exception), do: []
end
