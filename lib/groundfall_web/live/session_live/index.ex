defmodule GroundfallWeb.SessionLive.Index do
  @moduledoc """
  Every session on this machine: what runs, what it takes, and the
  buttons to start, stop, open and remove one.
  """

  use GroundfallWeb, :live_view

  import GroundfallWeb.SessionComponents

  alias Groundfall.Events
  alias Groundfall.Names
  alias Groundfall.Sessions
  alias Groundfall.Settings
  alias Groundfall.Templates
  alias GroundfallWeb.Errors
  alias GroundfallWeb.Units

  @refresh 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Events.subscribe(:control)
      Process.send_after(self(), :refresh, @refresh)
    end

    {:ok, socket |> assign(:page_title, "Sessions") |> assign(:busy, %{}) |> load()}
  end

  defp load(socket) do
    entries =
      for session <- Sessions.list() do
        {cpus, memory_mb} = Sessions.resources(session)
        %{session: session, cpus: cpus, memory_mb: memory_mb, usage: Sessions.usage(session)}
      end

    socket
    |> assign(:entries, entries)
    |> assign(:templates, Enum.map(Templates.list(), & &1.name))
    |> assign(:default_template, Settings.get(:template))
  end

  @impl true
  def handle_event("create", %{"name" => name, "template" => template}, socket) do
    name = if String.trim(name) == "", do: Names.generate(), else: String.trim(name)

    cond do
      not Names.valid?(name) ->
        {:noreply, put_flash(socket, :error, "Session names are lowercase letters, digits and dashes")}

      Enum.any?(socket.assigns.entries, &(&1.session.name == name)) ->
        {:noreply, put_flash(socket, :error, "#{name} already exists")}

      true ->
        {:noreply, run(socket, name, "creating", fn -> Sessions.ensure(name, template: template) end)}
    end
  end

  def handle_event("start", %{"name" => name}, socket),
    do: {:noreply, run(socket, name, "starting", fn -> Sessions.ensure(name) end)}

  def handle_event("stop", %{"name" => name}, socket),
    do: {:noreply, run(socket, name, "stopping", fn -> Sessions.stop(name) end)}

  def handle_event("remove", %{"name" => name}, socket),
    do: {:noreply, run(socket, name, "removing", fn -> Sessions.remove(name) end)}

  # Booting a VM, and more so running its template, takes a while. The
  # work happens off to the side and the card shows what is under way.
  defp run(socket, name, label, fun) do
    if Map.has_key?(socket.assigns.busy, name) do
      socket
    else
      socket
      |> assign(:busy, Map.put(socket.assigns.busy, name, label))
      |> start_async({:operation, name, label}, fun)
    end
  end

  @impl true
  def handle_async({:operation, name, label}, result, socket) do
    socket = socket |> assign(:busy, Map.delete(socket.assigns.busy, name)) |> load()

    case result do
      {:ok, {:error, error}} -> {:noreply, put_flash(socket, :error, "#{name}: #{Errors.message(error)}")}
      {:exit, reason} -> {:noreply, put_flash(socket, :error, "#{name}: #{label} failed: #{inspect(reason)}")}
      {:ok, _done} -> {:noreply, socket}
    end
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh)
    {:noreply, load(socket)}
  end

  def handle_info({:control_changed, _resource}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  # Sessions being created have no record, and so no card, until their
  # VM is being booted.
  defp pending(busy, entries) do
    names = MapSet.new(entries, & &1.session.name)
    Enum.reject(busy, fn {name, _label} -> name in names end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="text-xl font-semibold">Sessions</h1>
          <p class="text-sm text-base-content/60">
            Each is a VM of its own, a tmux session in it and an agent in that.
          </p>
        </div>
        <form id="create-session" phx-submit="create" class="flex flex-wrap items-end gap-2">
          <div>
            <label for="session-name" class="text-xs font-medium block">Name</label>
            <input
              type="text"
              id="session-name"
              name="name"
              placeholder="generated"
              autocomplete="off"
              pattern="[a-z0-9]+(-[a-z0-9]+)*"
              class="input input-sm w-44 font-mono"
            />
          </div>
          <div>
            <label for="session-template" class="text-xs font-medium block">Template</label>
            <select id="session-template" name="template" class="select select-sm">
              <option :for={template <- @templates} value={template} selected={template == @default_template}>
                {template}
              </option>
            </select>
          </div>
          <button id="create-session-submit" class="btn btn-sm btn-primary">
            <.icon name="hero-plus" class="size-4" /> New session
          </button>
        </form>
      </div>

      <div
        :for={{name, label} <- pending(@busy, @entries)}
        id={"pending-#{name}"}
        class="alert"
      >
        <span class="loading loading-spinner loading-sm"></span>
        <span><span class="font-mono">{name}</span>: {label}</span>
      </div>

      <p :if={@entries == [] and @busy == %{}} id="no-sessions" class="text-sm text-base-content/60 py-8 text-center">
        No sessions yet. Create one here, or run <code class="font-mono">gnd</code> in a shell.
      </p>

      <ul id="sessions" role="list" class="grid gap-3 sm:grid-cols-2">
        <li
          :for={entry <- @entries}
          id={"session-#{entry.session.name}"}
          class="card border border-base-300 bg-base-100 shadow-sm transition-shadow hover:shadow-md"
        >
          <div class="card-body p-4 gap-2">
            <.link navigate={~p"/sessions/#{entry.session.name}"} class="flex items-center justify-between">
              <span class="font-medium font-mono">{entry.session.name}</span>
              <.status_badge status={entry.session.status} busy={@busy[entry.session.name]} />
            </.link>
            <div class="text-xs text-base-content/60">
              {entry.session.agent} &middot; template {entry.session.template || "none"} &middot; {entry.cpus} vCPU
              &middot; used {Units.ago(entry.session.last_attached_at)}
            </div>
            <.usage usage={entry.usage} ceiling_mb={entry.memory_mb} />
            <div class="card-actions justify-end pt-1">
              <button
                id={"remove-#{entry.session.name}"}
                phx-click="remove"
                phx-value-name={entry.session.name}
                disabled={@busy[entry.session.name] != nil}
                class="btn btn-xs btn-ghost text-error"
                data-confirm={"Remove #{entry.session.name}? Its disk and everything on it are deleted."}
              >
                <.icon name="hero-trash" class="size-3" /> Remove
              </button>
              <button
                :if={entry.session.status == :stopped}
                id={"start-#{entry.session.name}"}
                phx-click="start"
                phx-value-name={entry.session.name}
                disabled={@busy[entry.session.name] != nil}
                class="btn btn-xs btn-outline"
              >
                <.icon name="hero-play" class="size-3" /> Start
              </button>
              <button
                :if={entry.session.status != :stopped}
                id={"stop-#{entry.session.name}"}
                phx-click="stop"
                phx-value-name={entry.session.name}
                disabled={@busy[entry.session.name] != nil}
                class="btn btn-xs btn-outline"
                data-confirm={"Stop #{entry.session.name}? The agent in it is stopped. Its disk is kept."}
              >
                <.icon name="hero-stop" class="size-3" /> Stop
              </button>
              <.link
                id={"terminal-#{entry.session.name}"}
                navigate={~p"/sessions/#{entry.session.name}/terminal"}
                class="btn btn-xs btn-primary"
              >
                <.icon name="hero-command-line" class="size-3" /> Terminal
              </.link>
            </div>
          </div>
        </li>
      </ul>

      <footer class="text-xs text-base-content/60 border-t border-base-300 pt-4">
        From a shell on this machine: <code class="font-mono">gnd &lt;session&gt;</code>
        attaches over ssh and tmux, creating the session if needed. The
        <a href={~p"/gnd"} class="link" id="gnd-script-link"><code>gnd</code> script</a>
        is all it takes.
      </footer>
    </Layouts.app>
    """
  end
end
