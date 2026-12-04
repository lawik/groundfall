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

  @spec start(keyword()) :: GenServer.on_start()
  def start(opts), do: GenServer.start(__MODULE__, Keyword.put_new(opts, :parent, self()))

  @spec send_input(pid(), iodata()) :: :ok
  def send_input(pid, data), do: GenServer.cast(pid, {:input, data})

  @doc "Tells tmux in the guest that the client is now `cols` by `rows`."
  @spec resize(Path.t(), String.t(), pos_integer(), pos_integer()) :: :ok
  def resize(attach, session, cols, rows) do
    Task.start(fn ->
      command = "tmux resize-window -t '#{session}' -x #{cols} -y #{rows}"
      System.cmd("sh", ["-c", ~s(exec "$0" "$1" < /dev/null), attach, command], stderr_to_stdout: true)
    end)

    :ok
  end

  @doc "The command run in the guest: the session's tmux, sized to the browser's terminal."
  @spec remote_command(String.t(), pos_integer(), pos_integer()) :: String.t()
  def remote_command(session, cols, rows) do
    "stty cols #{cols} rows #{rows}; " <>
      "exec env TERM=#{@term} tmux -u new-session -A -s '#{session}' #{Seed.agent_script_path()}"
  end

  @impl true
  def init(opts) do
    parent = Keyword.fetch!(opts, :parent)
    Process.monitor(parent)

    port =
      Port.open({:spawn_executable, Keyword.fetch!(opts, :attach)}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [remote_command(Keyword.fetch!(opts, :session), opts[:cols] || 80, opts[:rows] || 24)],
        env: [{~c"TERM", String.to_charlist(@term)}, {~c"GND_TTY", ~c"force"}]
      ])

    {:ok, %{port: port, parent: parent}}
  end

  @impl true
  def handle_cast({:input, data}, state) do
    if state.port, do: Port.command(state.port, data)
    {:noreply, state}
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
  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{port: port}) when is_port(port) do
    Port.close(port)
  catch
    _kind, _reason -> :ok
  end

  def terminate(_reason, _state), do: :ok
end
