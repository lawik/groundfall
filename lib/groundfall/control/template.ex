defmodule Groundfall.Control.Template do
  @moduledoc """
  A stored template: a shell script run once inside a new session's VM.

  Templates with the name of a built-in one take its place. See
  `Groundfall.Templates` for how they are looked up and applied.
  """

  use Ash.Resource,
    otp_app: :groundfall,
    domain: Groundfall.Control,
    data_layer: AshSqlite.DataLayer,
    simple_notifiers: [Groundfall.Control.Announcer]

  sqlite do
    table "templates"
    repo Groundfall.Repo
  end

  actions do
    defaults [:read, :destroy]

    create :put do
      accept [:name, :script]
      upsert? true
    end
  end

  validations do
    validate match(:name, ~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/), message: "must be lowercase letters, digits and dashes"
  end

  attributes do
    attribute :name, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :script, :string, allow_nil?: false, public?: true, constraints: [trim?: false]
    timestamps()
  end
end
