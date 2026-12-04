defmodule Groundfall.Control.TemplateVar do
  @moduledoc """
  A variable every template script sees in its environment.

  Variables end up inside the guest, so they are for choices such as a
  model name and not for secrets; credentials belong in a
  `Groundfall.Control.HeaderRule`, which the guest never sees.
  """

  use Ash.Resource,
    otp_app: :groundfall,
    domain: Groundfall.Control,
    data_layer: AshSqlite.DataLayer,
    simple_notifiers: [Groundfall.Control.Announcer],
    extensions: [AshJsonApi.Resource]

  sqlite do
    table "template_vars"
    repo Groundfall.Repo
  end

  json_api do
    type "template_var"

    primary_key do
      keys([:name])
      delimiter "|"
    end

    routes do
      base("/template_vars")

      index :read
      post(:put)
      delete :destroy, path_param_is_composite_key: :id
    end
  end

  actions do
    defaults [:read, :destroy]

    create :put do
      accept [:name, :value]
      upsert? true
    end
  end

  validations do
    validate match(:name, ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/), message: "must be a shell variable name"

    validate fn changeset, _context ->
      name = Ash.Changeset.get_attribute(changeset, :name)

      if is_binary(name) and String.starts_with?(name, "GND_"),
        do: {:error, field: :name, message: "GND_ names are set by groundfall"},
        else: :ok
    end
  end

  attributes do
    attribute :name, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :value, :string, allow_nil?: false, public?: true, constraints: [trim?: false, allow_empty?: true]
    timestamps()
  end
end
