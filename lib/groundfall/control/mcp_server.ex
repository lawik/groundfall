defmodule Groundfall.Control.McpServer do
  @moduledoc """
  An MCP server made available to the agent in every session.

  A `:stdio` server is a command run inside the guest. An `:http` or
  `:sse` server is a URL the agent connects to from inside the guest,
  which means through the proxy: authentication for it can be added
  there with a `Groundfall.Control.HeaderRule` and never enter the VM.
  """

  use Ash.Resource,
    otp_app: :groundfall,
    domain: Groundfall.Control,
    data_layer: AshSqlite.DataLayer,
    simple_notifiers: [Groundfall.Control.Announcer]

  sqlite do
    table "mcp_servers"
    repo Groundfall.Repo
  end

  actions do
    defaults [:read, :destroy]

    create :put do
      accept [:name, :transport, :command, :args, :env, :url, :headers]
      upsert? true
    end
  end

  attributes do
    attribute :name, :string, primary_key?: true, allow_nil?: false, public?: true

    attribute :transport, :atom,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:stdio, :http, :sse]]

    attribute :command, :string, public?: true
    attribute :args, {:array, :string}, allow_nil?: false, default: [], public?: true
    attribute :env, :map, allow_nil?: false, default: %{}, public?: true
    attribute :url, :string, public?: true
    attribute :headers, :map, allow_nil?: false, default: %{}, public?: true
    timestamps()
  end
end
