defmodule GroundfallWeb.TerminalLive do
  @moduledoc """
  A session's terminal in the browser, rendered with xterm.js.

  The page reports that it is ready, with its size, before anything is
  started, so nothing boots for a crawler or a test. A session that is
  stopped is started first, exactly as `gnd <name>` would.
  """

  use GroundfallWeb, :live_view

  alias Groundfall.Sessions
  alias Groundfall.Terminal
  alias GroundfallWeb.Errors

  @impl true
  def mount(%{"name" => name}, _session, socket) do
    case Sessions.fetch(name) do
      {:ok, session} ->
        {:ok,
         socket
         |> assign(:page_title, name)
         |> assign(:name, session.name)
         |> assign(:state, :waiting)
         |> assign(:size, nil)
         |> assign(:attach, nil)
         |> assign(:bridge, nil)}

      {:error, message} ->
        {:ok, socket |> put_flash(:error, message) |> push_navigate(to: ~p"/")}
    end
  end

  @impl true
  def handle_event("ready", %{"cols" => cols, "rows" => rows}, %{assigns: %{state: :waiting}} = socket)
      when is_integer(cols) and is_integer(rows) do
    {:noreply, socket |> assign(:size, {cols, rows}) |> connect()}
  end

  def handle_event("ready", _params, socket), do: {:noreply, socket}

  def handle_event("reconnect", _params, %{assigns: %{state: state, size: {_cols, _rows}}} = socket)
      when state in [:exited, :failed] do
    {:noreply, socket |> push_event("terminal_reset", %{}) |> connect()}
  end

  def handle_event("reconnect", _params, socket), do: {:noreply, socket}

  def handle_event("input", %{"data" => data}, socket) when is_binary(data) do
    if socket.assigns.bridge, do: Terminal.send_input(socket.assigns.bridge, data)
    {:noreply, socket}
  end

  def handle_event("resize", %{"cols" => cols, "rows" => rows}, socket) when is_integer(cols) and is_integer(rows) do
    # The pty keeps the size it was opened with, but tmux can be told
    # to lay the window out again for the new one.
    if socket.assigns.bridge, do: Terminal.resize(socket.assigns.attach, socket.assigns.name, cols, rows)
    {:noreply, assign(socket, :size, {cols, rows})}
  end

  defp connect(socket) do
    name = socket.assigns.name
    socket |> assign(:state, :starting) |> start_async(:ensure, fn -> Sessions.ensure(name) end)
  end

  @impl true
  def handle_async(:ensure, {:ok, {:ok, _session, attach}}, socket) do
    {cols, rows} = socket.assigns.size

    case Terminal.start(attach: attach, session: socket.assigns.name, cols: cols, rows: rows) do
      {:ok, bridge} ->
        {:noreply, socket |> assign(:state, :connected) |> assign(:attach, attach) |> assign(:bridge, bridge)}

      {:error, reason} ->
        {:noreply,
         socket |> assign(:state, :failed) |> put_flash(:error, "Could not open the terminal: #{inspect(reason)}")}
    end
  end

  def handle_async(:ensure, {:ok, {:error, error}}, socket),
    do: {:noreply, socket |> assign(:state, :failed) |> put_flash(:error, Errors.message(error))}

  def handle_async(:ensure, {:exit, reason}, socket),
    do:
      {:noreply,
       socket |> assign(:state, :failed) |> put_flash(:error, "Starting the session failed: #{inspect(reason)}")}

  @impl true
  def handle_info({:terminal_data, data}, socket) do
    {:noreply, push_event(socket, "terminal_output", %{data: Base.encode64(data)})}
  end

  def handle_info({:terminal_exit, _status}, socket) do
    {:noreply, socket |> assign(:bridge, nil) |> assign(:state, :exited)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} wide>
      <div class="flex items-center gap-3">
        <.link navigate={~p"/sessions/#{@name}"} class="btn btn-sm btn-ghost btn-square" aria-label="Back to session">
          <.icon name="hero-arrow-left" class="size-4" />
        </.link>
        <div class="flex-1">
          <h1 class="text-xl font-semibold font-mono">{@name}</h1>
          <p class="text-sm text-base-content/60">
            the same tmux session as <code class="font-mono">gnd {@name}</code>
          </p>
        </div>
        <span :if={@state == :starting} id="terminal-starting" class="badge badge-warning gap-1">
          <span class="loading loading-spinner loading-xs"></span> starting
        </span>
        <span :if={@state == :exited} id="terminal-exited" class="badge badge-warning">disconnected</span>
        <span :if={@state == :failed} id="terminal-failed" class="badge badge-error">failed</span>
        <button :if={@state in [:exited, :failed]} id="terminal-reconnect" phx-click="reconnect" class="btn btn-sm">
          <.icon name="hero-arrow-path" class="size-4" /> Reconnect
        </button>
      </div>

      <div
        id="terminal"
        phx-hook="Terminal"
        phx-update="ignore"
        class="rounded-lg border border-base-300 bg-black p-2 h-[calc(100vh-13rem)] min-h-[20rem]"
      >
      </div>
    </Layouts.app>
    """
  end
end
