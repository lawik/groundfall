defmodule Groundfall.Control.Session do
  @moduledoc """
  A named agent session and the VM that belongs to it.

  Sessions never share a VM: the name identifies the VM, its disk, the
  tmux session inside it and the agent conversation. `template` names
  the template the VM is set up from the first time it boots. `cpus` and
  `memory_mb` left unset follow the settings at each boot.
  """

  use Ash.Resource,
    otp_app: :groundfall,
    domain: Groundfall.Control,
    data_layer: AshSqlite.DataLayer,
    simple_notifiers: [Groundfall.Control.Announcer],
    extensions: [AshJsonApi.Resource]

  alias Ash.Error.Action.InvalidArgument

  sqlite do
    table "sessions"
    repo Groundfall.Repo
  end

  json_api do
    type "session"

    # The name is the id. The delimiter cannot occur in a name, so the
    # dashes in names never split one.
    primary_key do
      keys([:name])
      delimiter "|"
    end

    # Each lifecycle route names what it does in its path. Nothing is a
    # DELETE, so "remove this session and its disk" cannot be read off a
    # verb by a client that meant something smaller.
    routes do
      base("/sessions")

      index :read
      get :read, path_param_is_composite_key: :id
      post :launch, route: "/launch"
      route(:post, "/:name/start", :start)
      route(:post, "/:name/stop", :stop)
      route(:post, "/:name/remove", :remove)
      route(:get, "/:name/activity", :activity)
    end
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      accept [:name, :agent, :image, :template, :cpus, :memory_mb, :disk_gb]
      change {Groundfall.Control.Session.AssignMac, []}
    end

    update :update do
      accept [:status, :cpus, :memory_mb, :last_attached_at]
    end

    create :launch do
      description """
      Create a session and boot its VM, returning once it is ready (a few
      seconds, longer when the template installs things). Without a name
      one is generated; without a template the default one is used.
      """

      accept [:name, :template, :cpus, :memory_mb]
      allow_nil_input [:name]
      transaction? false

      change Groundfall.Control.Session.Defaults
      change {Groundfall.Control.Session.AssignMac, []}
      change Groundfall.Control.Session.Boot
    end

    # Starting, stopping and removing take as long as the VM does, and
    # the session's own process writes to its record meanwhile. They are
    # generic actions so that no write to the database is held open
    # around them.
    action :start, :struct do
      description "Boot a stopped session's VM again, on its existing disk, and wait until it is ready."
      constraints instance_of: __MODULE__
      argument :name, :string, allow_nil?: false

      run fn input, _context ->
        with {:ok, session} <- Groundfall.Sessions.fetch(input.arguments.name),
             {:ok, session, _attach} <- Groundfall.Sessions.boot(session) do
          {:ok, session}
        else
          {:error, message} -> {:error, InvalidArgument.exception(field: :name, message: message)}
        end
      end
    end

    action :stop, :struct do
      description "Shut a session's VM down. The agent in it stops; the disk is kept and start boots it again."
      constraints instance_of: __MODULE__
      argument :name, :string, allow_nil?: false

      run fn input, _context ->
        with :ok <- Groundfall.Sessions.stop(input.arguments.name),
             {:ok, session} <- Groundfall.Sessions.fetch(input.arguments.name) do
          {:ok, session}
        else
          {:error, message} -> {:error, InvalidArgument.exception(field: :name, message: message)}
        end
      end
    end

    action :remove do
      description "Stop a session and delete it for good, disk included."
      argument :name, :string, allow_nil?: false

      run fn input, _context ->
        with {:error, message} <- Groundfall.Sessions.remove(input.arguments.name),
             do: {:error, InvalidArgument.exception(field: :name, message: message)}
      end
    end

    action :activity, {:array, :map} do
      description """
      What a session's guest did on the network lately, newest first:
      connections and what was decided for them (mitm, passthrough,
      deny), relayed requests with their response status, and refused
      lookups. Kept in memory since the service started.
      """

      argument :name, :string, allow_nil?: false
      argument :limit, :integer, default: 100, constraints: [min: 1, max: 500]

      run fn input, _context ->
        entries =
          for entry <- Groundfall.Activity.recent(input.arguments.name, input.arguments.limit) do
            %{at: DateTime.to_iso8601(entry.at), kind: entry.kind, outcome: entry.action, summary: entry.summary}
          end

        {:ok, entries}
      end
    end
  end

  validations do
    validate {Groundfall.Control.Session.ValidName, []}, on: [:create]
  end

  attributes do
    attribute :name, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :agent, :string, allow_nil?: false, public?: true
    attribute :image, :string, allow_nil?: false, public?: true
    attribute :template, :string, public?: true
    attribute :cpus, :integer, public?: true, constraints: [min: 1]
    attribute :memory_mb, :integer, public?: true, constraints: [min: 256]
    attribute :disk_gb, :integer, allow_nil?: false, public?: true, constraints: [min: 4]
    attribute :mac, :string, allow_nil?: false, public?: true

    attribute :status, :atom,
      allow_nil?: false,
      default: :stopped,
      public?: true,
      constraints: [one_of: [:stopped, :starting, :running]]

    attribute :last_attached_at, :utc_datetime, public?: true
    timestamps()
  end
end
