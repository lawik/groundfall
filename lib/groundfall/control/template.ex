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
    simple_notifiers: [Groundfall.Control.Announcer],
    extensions: [AshJsonApi.Resource]

  sqlite do
    table "templates"
    repo Groundfall.Repo
  end

  json_api do
    type "template"

    primary_key do
      keys([:name])
      delimiter "|"
    end

    routes do
      base("/templates")

      index :read
      get :read, path_param_is_composite_key: :id
      post(:put)
      delete :destroy, path_param_is_composite_key: :id
      route(:get, "/available", :available)
    end
  end

  actions do
    defaults [:read, :destroy]

    action :available, {:array, :map} do
      description """
      Every template a session can be created from: the stored ones and
      the built-in ones they do not replace, each with its script and
      whether it is the default for new sessions.
      """

      run fn _input, _context ->
        default = Groundfall.Settings.get(:template)

        {:ok,
         for template <- Groundfall.Templates.list() do
           %{name: template.name, source: template.source, default: template.name == default, script: template.script}
         end}
      end
    end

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
