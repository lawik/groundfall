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
    simple_notifiers: [Groundfall.Control.Announcer]

  sqlite do
    table "sessions"
    repo Groundfall.Repo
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
