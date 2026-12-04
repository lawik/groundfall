defmodule Groundfall.Control.HeaderRule do
  @moduledoc """
  A request header the proxy sets on intercepted requests to matching
  hosts, replacing whatever the guest sent.

  This is the mechanism for keeping credentials out of VMs: the secret
  is stored here on the host and joins the request after it has left the
  guest.
  """

  use Ash.Resource,
    otp_app: :groundfall,
    domain: Groundfall.Control,
    data_layer: AshSqlite.DataLayer,
    simple_notifiers: [Groundfall.Control.Reloader, Groundfall.Control.Announcer],
    extensions: [AshJsonApi.Resource]

  sqlite do
    table "header_rules"
    repo Groundfall.Repo
  end

  json_api do
    type "header_rule"

    primary_key do
      keys([:host, :header])
      delimiter "|"
    end

    routes do
      base("/header_rules")

      index :read
      post(:put)
      delete :destroy, path_param_is_composite_key: :id
    end
  end

  actions do
    defaults [:read, :destroy]

    create :put do
      accept [:host, :header, :value]
      upsert? true
    end
  end

  attributes do
    attribute :host, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :header, :string, primary_key?: true, allow_nil?: false, public?: true
    # Written through the API, never read back through it.
    attribute :value, :string, allow_nil?: false, public?: false, sensitive?: true
    timestamps()
  end
end
