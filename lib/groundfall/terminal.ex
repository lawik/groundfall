defmodule Groundfall.Terminal do
  @moduledoc """
  Bridges a browser terminal to a session's tmux.

  Runs the session's attach script, the same one `gnd` execs, as a port
  with a terminal forced on the far end. Raw bytes flow port -> parent
  process as `{:terminal_data, binary}` messages and back in through
  `send_input/2`; `{:terminal_exit, status}` says the connection ended.

  The bridge monitors its parent (the LiveView) and stops when it goes
  away. The tmux session in the guest stays, that is the point.
  """

  use GenServer

  alias Groundfall.Seed

  # The far end of the bridge is xterm.js whatever the service's own
  # environment says, and a service usually has no TERM at all.
  @term "xterm-256color"
  @tty_dir "/run/groundfall-web"

  @spec start(keyword()) :: GenServer.on_start()
  def start(opts), do: GenServer.start(__MODULE__, Keyword.put_new(opts, :parent, self()))

  @spec send_input(pid(), iodata()) :: :ok
  def send_input(pid, data), do: GenServer.cast(pid, {:input, data})

  @doc """
  Makes the far end of the bridge `cols` by `rows`.

  The bridge has no terminal of its own whose size ssh could pass on,
  so the size is set on the guest's pty directly, from a second
  connection. The kernel tells tmux, as it would for a window being
  resized. Sizes are applied one at a time and only the latest of a
  burst is kept, so dragging a window's edge ends at the final size.
  """
  @spec resize(pid(), pos_integer(), pos_integer()) :: :ok
  def resize(pid, cols, rows), do: GenServer.cast(pid, {:resize, cols, rows})

  @doc """
  The command run in the guest: the session's tmux, sized to the
  browser's terminal. It leaves the name of its pty where `resize/4`
  finds it.
  """
  @spec remote_command(String.t(), String.t(), pos_integer(), pos_integer()) :: String.t()
  def remote_command(session, id, cols, rows) do
    "mkdir -p #{@tty_dir}; trap 'rm -f #{tty_file(id)}' EXIT HUP TERM; tty > #{tty_file(id)}; " <>
      "stty cols #{cols} rows #{rows}; " <>
      "env TERM=#{@term} tmux -u new-session -A -s '#{session}' #{Seed.agent_script_path()}"
  end

  @doc """
  The command that detaches whatever browser terminals a previous run
  of the service left attached in the guest. Their bridges died with
  it; left alone, each would go on holding the tmux window to its size.
  """
  @spec cleanup_command() :: String.t()
  def cleanup_command() do
    "for f in #{@tty_dir}/*.tty; do [ -e \"$f\" ] || continue; " <>
      "tmux detach-client -t \"$(cat \"$f\")\"; rm -f \"$f\"; done 2>/dev/null; true"
  end

  defp tty_file(id), do: "#{@tty_dir}/#{id}.tty"

  @impl true
  def init(opts) do
    parent = Keyword.fetch!(opts, :parent)
    Process.monitor(parent)

    port =
      Port.open({:spawn_executable, Keyword.fetch!(opts, :attach)}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [
          remote_command(
            Keyword.fetch!(opts, :session),
            Keyword.fetch!(opts, :id),
            opts[:cols] || 80,
            opts[:rows] || 24
          )
        ],
        env: [{~c"TERM", String.to_charlist(@term)}, {~c"GND_TTY", ~c"force"}]
      ])

    state = %{port: port, parent: parent, attach: Keyword.fetch!(opts, :attach), id: Keyword.fetch!(opts, :id)}
    {:ok, Map.merge(state, %{resizing: nil, next_size: nil})}
  end

  @impl true
  def handle_cast({:input, data}, state) do
    if state.port, do: Port.command(state.port, data)
    {:noreply, state}
  end

  def handle_cast({:resize, cols, rows}, %{resizing: nil} = state), do: {:noreply, start_resize(state, cols, rows)}
  def handle_cast({:resize, cols, rows}, state), do: {:noreply, %{state | next_size: {cols, rows}}}

  defp start_resize(state, cols, rows) do
    command = "stty -F \"$(cat #{tty_file(state.id)})\" cols #{cols} rows #{rows}"

    {_pid, ref} =
      spawn_monitor(fn ->
        System.cmd("sh", ["-c", ~s(exec "$0" "$1" < /dev/null), state.attach, command], stderr_to_stdout: true)
      end)

    %{state | resizing: ref, next_size: nil}
  end

  @impl true
  def handle_info({port, {:data, data}}, %{port: port} = state) do
    send(state.parent, {:terminal_data, data})
    {:noreply, state}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    send(state.parent, {:terminal_exit, status})
    {:stop, :normal, %{state | port: nil}}
  end

  def handle_info({:DOWN, _ref, :process, parent, _reason}, %{parent: parent} = state), do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{resizing: ref} = state) do
    case state.next_size do
      nil -> {:noreply, %{state | resizing: nil}}
      {cols, rows} -> {:noreply, start_resize(%{state | resizing: nil}, cols, rows)}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{port: port}) when is_port(port) do
    # Closing the port only closes ssh's input, which ssh survives with
    # the tmux client in the guest still attached. Ending ssh is what
    # hangs the guest's pty up.
    with {:os_pid, pid} <- Port.info(port, :os_pid), do: System.cmd("kill", [Integer.to_string(pid)])
    Port.close(port)
  catch
    _kind, _reason -> :ok
  end

  def terminate(_reason, _state), do: :ok
end
