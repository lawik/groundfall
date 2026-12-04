defmodule Groundfall.Repo do
  @moduledoc """
  The SQLite database holding settings, policy and the session list.
  """

  use AshSqlite.Repo, otp_app: :groundfall

  @impl true
  def init(_type, config) do
    {:ok, Keyword.put_new(config, :database, Groundfall.Paths.database())}
  end

  @impl true
  def min_sqlite_version(), do: %Version{major: 3, minor: 35, patch: 0}

  # Let Ash wrap write actions in a transaction, so a multi-step action
  # rolls back as a unit. Requires a non-zero `busy_timeout`, which the
  # driver sets by default.
  @impl true
  def write_transactions?(), do: true
end
