defmodule Groundfall.Sessions do
  @moduledoc """
  Starting, finding and stopping sessions.

  A session is a record in the database (`Groundfall.Control.Session`)
  and, while it runs, a VM plus a `Groundfall.Sessions.Server` process
  holding the host side of that VM together. The VM is not a child of
  this application: it keeps running when the service stops and is
  picked up again by `adopt_running/0` when the service comes back.
  """

  alias Groundfall.Control
  alias Groundfall.Names
  alias Groundfall.Paths
  alias Groundfall.Proxy.Capture
  alias Groundfall.Sessions.Server
  alias Groundfall.Settings
  alias Groundfall.Templates
  alias Groundfall.Vmm

  require Logger

  @registry Groundfall.Sessions.Registry
  @supervisor Groundfall.Sessions.Supervisor
  # Long enough for a template that installs things on first boot.
  @boot_timeout 1_020_000

  @doc """
  Makes sure the session `name` exists and is running, creating it and
  booting its VM as needed, and returns the path of the script that
  attaches a terminal to it. With `nil` a name is generated.

  A session that has to be created is set up from the template named by
  `:template`, or else by the `template` setting; that template has to
  exist. Asking for a template for a session that already exists is an
  error, since templates are only applied to new sessions.
  """
  @spec ensure(String.t() | nil, template: String.t()) ::
          {:ok, Control.Session.t(), Path.t()} | {:error, String.t()}
  def ensure(name, opts \\ []) do
    with {:ok, session} <- find_or_create(name || Names.generate(), opts[:template]), do: boot(session)
  end

  @doc "Boots `session`'s VM unless it runs already, and waits until it is ready."
  @spec boot(Control.Session.t()) :: {:ok, Control.Session.t(), Path.t()} | {:error, String.t()}
  def boot(session) do
    with {:ok, server} <- start_server(session.name),
         {:ok, attach} <- Server.await(server, @boot_timeout) do
      session = Control.update_session!(Control.get_session!(session.name), %{last_attached_at: DateTime.utc_now()})
      {:ok, session, attach}
    end
  end

  defp find_or_create(name, template) do
    case Control.get_session(name) do
      {:ok, _session} when is_binary(template) ->
        {:error, "#{name} already exists; a template is only applied when a session is created"}

      {:ok, session} ->
        {:ok, session}

      {:error, _not_found} ->
        create(name, template || Settings.get(:template))
    end
  end

  defp create(name, template) do
    with {:ok, template} <- Templates.fetch(template) do
      attributes = %{
        name: name,
        agent: Settings.get(:agent),
        image: Settings.get(:image),
        template: template.name,
        disk_gb: Settings.get(:disk_gb)
      }

      case Control.create_session(attributes) do
        {:ok, session} -> {:ok, session}
        {:error, error} -> {:error, error_message(error)}
      end
    end
  end

  defp start_server(name) do
    case DynamicSupervisor.start_child(@supervisor, {Server, name}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, "could not start session #{name}: #{inspect(reason)}"}
    end
  end

  @doc "Shuts the session's VM down. Its disk is kept."
  @spec stop(String.t()) :: :ok | {:error, String.t()}
  def stop(name) do
    with {:ok, session} <- fetch(name) do
      case Registry.lookup(@registry, name) do
        [{pid, _value}] -> Server.stop(pid)
        [] -> Vmm.impl().stop(Paths.session(name), 15_000)
      end

      Control.update_session!(session, %{status: :stopped})
      :ok
    end
  end

  @doc "Stops the session and deletes it, disk included."
  @spec remove(String.t()) :: :ok | {:error, String.t()}
  def remove(name) do
    with {:ok, session} <- fetch(name) do
      discard(name)
      Control.destroy_session!(session)
      :ok
    end
  end

  @doc "Stops the VM of the session `name` and deletes everything it has on the host but its record."
  @spec discard(String.t()) :: :ok
  def discard(name) do
    case Registry.lookup(@registry, name) do
      [{pid, _value}] -> Server.stop(pid)
      [] -> Vmm.impl().stop(Paths.session(name), 15_000)
    end

    File.rm_rf!(Paths.session(name))
    Groundfall.Activity.forget(name)
    Capture.clear(name)
    :ok
  end

  @doc "The session named `name`."
  @spec fetch(String.t()) :: {:ok, Control.Session.t()} | {:error, String.t()}
  def fetch(name) do
    case Control.get_session(name) do
      {:ok, session} -> {:ok, session}
      {:error, _not_found} -> {:error, "no session named #{name}"}
    end
  end

  @doc "Every session, most recently used first."
  @spec list() :: [Control.Session.t()]
  def list() do
    Enum.sort_by(Control.list_sessions!(), &(&1.last_attached_at || &1.inserted_at), {:desc, DateTime})
  end

  @doc """
  Brings the database in line with reality after a service start:
  sessions whose VM is still running get their server back, the rest are
  marked stopped.
  """
  @spec adopt_running() :: :ok
  def adopt_running() do
    for session <- Control.list_sessions!(), session.status != :stopped do
      if Vmm.impl().running?(Paths.session(session.name)) do
        Logger.info("#{session.name}: VM still running, adopting it")
        start_server(session.name)
      else
        Control.update_session!(session, %{status: :stopped})
      end
    end

    :ok
  end

  @doc """
  What the session takes on the host right now: the memory its VM holds
  (`nil` unless it runs) and the size of its disk layer, both in bytes.
  """
  @spec usage(Control.Session.t()) :: %{memory_bytes: non_neg_integer() | nil, disk_bytes: non_neg_integer()}
  def usage(session) do
    dir = Paths.session(session.name)

    disk =
      case File.stat(Path.join(dir, "disk.qcow2")) do
        {:ok, stat} -> stat.size
        {:error, _none} -> 0
      end

    %{memory_bytes: if(session.status == :running, do: Vmm.impl().memory_bytes(dir)), disk_bytes: disk}
  end

  @doc "The vCPU count and memory ceiling (MB) a session's VM boots with."
  @spec resources(Control.Session.t()) :: {pos_integer(), pos_integer()}
  def resources(session) do
    cpus = session.cpus || Settings.get(:cpus) || System.schedulers_online()
    memory = session.memory_mb || Settings.get(:memory_mb) || max(div(host_memory_mb(), 2), 1024)
    {cpus, memory}
  end

  defp host_memory_mb() do
    case :os.type() do
      {:unix, :darwin} ->
        {output, 0} = System.cmd("sysctl", ["-n", "hw.memsize"])
        div(String.to_integer(String.trim(output)), 1_048_576)

      _linux ->
        [_all, kb] = Regex.run(~r/MemTotal:\s+(\d+) kB/, File.read!("/proc/meminfo"))
        div(String.to_integer(kb), 1024)
    end
  end

  defp error_message(%{errors: [first | _rest]}), do: Exception.message(first)
  defp error_message(error), do: Exception.message(error)
end
