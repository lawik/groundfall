defmodule Groundfall.Application do
  @moduledoc false

  use Application

  alias Groundfall.Net.Dns
  alias Groundfall.Paths

  @impl true
  def start(_type, _args) do
    File.mkdir_p!(Paths.home())
    File.chmod!(Paths.home(), 0o700)
    Dns.init()

    children =
      [
        {Phoenix.PubSub, name: Groundfall.PubSub},
        Groundfall.Activity,
        Groundfall.Repo,
        {Ecto.Migrator, repos: [Groundfall.Repo], skip: Application.get_env(:groundfall, :skip_migrations, false)},
        %{id: :load_policy, start: {__MODULE__, :load_policy, []}, restart: :temporary},
        Groundfall.Proxy,
        {Registry, keys: :unique, name: Groundfall.Sessions.Registry},
        {DynamicSupervisor, name: Groundfall.Sessions.Supervisor, strategy: :one_for_one},
        %{id: GroundfallWeb.Endpoint, start: {GroundfallWeb.Access, :start_endpoint, []}, type: :supervisor}
      ] ++ service_children()

    Supervisor.start_link(children, strategy: :one_for_one, name: Groundfall.Supervisor)
  end

  # Run in line with the other children, so the data plane never starts
  # before the policy it enforces has been read.
  @doc false
  @spec load_policy() :: :ignore
  def load_policy() do
    Groundfall.Settings.reload()
    Groundfall.Policy.reload()
    :ignore
  end

  # The parts that reach outside the BEAM: the control socket `gnd`
  # talks to, and re-adopting VMs left running. Tests leave them off.
  defp service_children() do
    if Application.get_env(:groundfall, :service, true) do
      [Groundfall.Api, Supervisor.child_spec({Task, &Groundfall.Sessions.adopt_running/0}, id: :adopt_running)]
    else
      []
    end
  end
end
