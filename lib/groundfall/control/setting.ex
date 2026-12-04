defmodule Groundfall.Control.Setting do
  @moduledoc """
  One stored setting. `Groundfall.Settings` knows the keys, their types
  and their defaults; this is only the storage.
  """

  use Ash.Resource,
    otp_app: :groundfall,
    domain: Groundfall.Control,
    data_layer: AshSqlite.DataLayer,
    simple_notifiers: [Groundfall.Control.Reloader, Groundfall.Control.Announcer]

  sqlite do
    table "settings"
    repo Groundfall.Repo
  end

  actions do
    defaults [:read, :destroy]

    create :put do
      accept [:key, :value]
      upsert? true
    end
  end

  attributes do
    attribute :key, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :value, :string, allow_nil?: false, public?: true, sensitive?: true
    timestamps()
  end
end
