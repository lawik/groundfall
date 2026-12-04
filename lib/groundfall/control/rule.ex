defmodule Groundfall.Control.Rule do
  @moduledoc """
  What to do with connections to hosts matching a pattern: intercept
  them (`:mitm`), let them through untouched (`:passthrough`), or refuse
  them (`:deny`). See `Groundfall.Policy` for how rules are matched.
  """

  use Ash.Resource,
    otp_app: :groundfall,
    domain: Groundfall.Control,
    data_layer: AshSqlite.DataLayer,
    simple_notifiers: [Groundfall.Control.Reloader, Groundfall.Control.Announcer]

  sqlite do
    table "rules"
    repo Groundfall.Repo
  end

  actions do
    defaults [:read, :destroy]

    create :put do
      accept [:host, :action]
      upsert? true
    end
  end

  attributes do
    attribute :host, :string, primary_key?: true, allow_nil?: false, public?: true

    attribute :action, :atom,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:mitm, :passthrough, :deny]]

    timestamps()
  end
end
