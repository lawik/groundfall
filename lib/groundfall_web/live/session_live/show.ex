defmodule GroundfallWeb.SessionLive.Show do
  @moduledoc """
  One session: its state, what its guest is doing on the network as it
  happens, and what its template and its console printed.
  """

  use GroundfallWeb, :live_view

  import GroundfallWeb.SessionComponents

  alias Groundfall.Activity
  alias Groundfall.Events
  alias Groundfall.Paths
  alias Groundfall.Sessions
  alias GroundfallWeb.Errors
  alias GroundfallWeb.Units

  @refresh 5_000
  @activity_shown 200
  @console_lines 80

  @impl true
  def mount(%{"name" => name}, _session, socket) do
    case Sessions.fetch(name) do
      {:ok, session} ->
        if connected?(socket) do
          Events.subscribe(:control)
          Events.subscribe({:activity, name})
          Process.send_after(self(), :refresh, @refresh)
        end

        {:ok,
         socket
         |> assign(:page_title, name)
         |> assign(:busy, nil)
         |> assign(:activity_empty?, Activity.recent(name, 1) == [])
         |> stream_configure(:activity, dom_id: &"activity-#{&1.id}")
         |> stream(:activity, Activity.recent(name, @activity_shown))
         |> load(session)}

      {:error, message} ->
        {:ok, socket |> put_flash(:error, message) |> push_navigate(to: ~p"/")}
    end
  end

  defp load(socket, session) do
    {cpus, memory_mb} = Sessions.resources(session)
    dir = Paths.session(session.name)

    socket
    |> assign(:session, session)
    |> assign(:cpus, cpus)
    |> assign(:memory_mb, memory_mb)
    |> assign(:usage, Sessions.usage(session))
    |> assign(:template_log, read(Path.join(dir, "template.log")))
    |> assign(:console, dir |> Path.join("console.log") |> read() |> tail())
  end

  defp reload(socket) do
    case Sessions.fetch(socket.assigns.session.name) do
      {:ok, session} -> load(socket, session)
      {:error, _removed} -> push_navigate(socket, to: ~p"/")
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, contents} -> contents
      {:error, _none} -> nil
    end
  end

  # The serial console is a terminal's output: colours and cursor moves
  # are noise once it is shown as text.
  defp tail(nil), do: nil

  defp tail(console) do
    console
    |> binary_slice(-min(byte_size(console), 64_000)..-1//1)
    |> String.replace(~r/\e\[[0-9;?]*[a-zA-Z]|\r/, "")
    |> String.split("\n")
    |> Enum.take(-@console_lines)
    |> Enum.join("\n")
    |> String.replace_invalid()
  end

  @impl true
  def handle_event("start", _params, socket), do: {:noreply, run(socket, "starting", &Sessions.ensure/1)}
  def handle_event("stop", _params, socket), do: {:noreply, run(socket, "stopping", &Sessions.stop/1)}
  def handle_event("remove", _params, socket), do: {:noreply, run(socket, "removing", &Sessions.remove/1)}

  defp run(%{assigns: %{busy: nil, session: %{name: name}}} = socket, label, fun),
    do: socket |> assign(:busy, label) |> start_async(:operation, fn -> fun.(name) end)

  defp run(socket, _label, _fun), do: socket

  @impl true
  def handle_async(:operation, result, socket) do
    socket = socket |> assign(:busy, nil) |> reload()

    case result do
      {:ok, {:error, error}} -> {:noreply, put_flash(socket, :error, Errors.message(error))}
      {:exit, reason} -> {:noreply, put_flash(socket, :error, "That failed: #{inspect(reason)}")}
      {:ok, _done} -> {:noreply, socket}
    end
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh)
    {:noreply, reload(socket)}
  end

  def handle_info({:control_changed, _resource}, socket), do: {:noreply, reload(socket)}

  def handle_info({:activity, entry}, socket) do
    {:noreply,
     socket |> assign(:activity_empty?, false) |> stream_insert(:activity, entry, at: 0, limit: @activity_shown)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex flex-wrap items-center gap-3">
        <.link navigate={~p"/"} class="btn btn-sm btn-ghost btn-square" aria-label="Back to sessions">
          <.icon name="hero-arrow-left" class="size-4" />
        </.link>
        <div class="flex-1 min-w-0">
          <h1 class="text-xl font-semibold font-mono flex items-center gap-2">
            {@session.name} <.status_badge status={@session.status} busy={@busy} />
          </h1>
          <p class="text-sm text-base-content/60">
            {@session.agent} &middot; image {@session.image} &middot; template {@session.template || "none"}
            &middot; {@cpus} vCPU &middot; used {Units.ago(@session.last_attached_at)}
          </p>
        </div>
        <div class="flex gap-2">
          <button
            id="remove-session"
            phx-click="remove"
            disabled={@busy != nil}
            class="btn btn-sm btn-ghost text-error"
            data-confirm={"Remove #{@session.name}? Its disk and everything on it are deleted."}
          >
            <.icon name="hero-trash" class="size-4" /> Remove
          </button>
          <button
            :if={@session.status == :stopped}
            id="start-session"
            phx-click="start"
            disabled={@busy != nil}
            class="btn btn-sm btn-outline"
          >
            <.icon name="hero-play" class="size-4" /> Start
          </button>
          <button
            :if={@session.status != :stopped}
            id="stop-session"
            phx-click="stop"
            disabled={@busy != nil}
            class="btn btn-sm btn-outline"
            data-confirm={"Stop #{@session.name}? The agent in it is stopped. Its disk is kept."}
          >
            <.icon name="hero-stop" class="size-4" /> Stop
          </button>
          <.link id="open-terminal" navigate={~p"/sessions/#{@session.name}/terminal"} class="btn btn-sm btn-primary">
            <.icon name="hero-command-line" class="size-4" /> Terminal
          </.link>
        </div>
      </div>

      <div class="card border border-base-300 bg-base-100">
        <div class="card-body p-4">
          <.usage usage={@usage} ceiling_mb={@memory_mb} />
        </div>
      </div>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-2">
          <div class="flex items-center gap-2">
            <h2 class="flex-1 font-medium">Network</h2>
            <.link
              id="session-traffic"
              navigate={~p"/traffic?#{[session: @session.name]}"}
              class="btn btn-xs btn-ghost"
            >
              <.icon name="hero-arrows-right-left" class="size-4" /> Whole requests
            </.link>
          </div>
          <p class="text-xs text-base-content/60">
            Connections the guest opened and what was decided for them, requests relayed for it, and
            names it was refused. Newest first; kept in memory only.
          </p>
          <p :if={@activity_empty?} id="no-activity" class="text-sm text-base-content/60">
            Nothing yet since the service started.
          </p>
          <div class="max-h-96 overflow-y-auto">
            <table class="table table-xs">
              <tbody id="activity" phx-update="stream">
                <tr :for={{id, entry} <- @streams.activity} id={id}>
                  <td class="w-20 tabular-nums text-base-content/60">{Calendar.strftime(entry.at, "%H:%M:%S")}</td>
                  <td class="w-24"><.outcome entry={entry} /></td>
                  <td class="font-mono break-all">{entry.summary}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </section>

      <section :if={@template_log} class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-2">
          <h2 class="font-medium">Template output</h2>
          <pre id="template-log" class="text-xs font-mono whitespace-pre-wrap max-h-64 overflow-y-auto">{@template_log}</pre>
        </div>
      </section>

      <details :if={@console} class="card border border-base-300 bg-base-100">
        <summary class="card-body p-4 cursor-pointer font-medium">Console</summary>
        <pre
          id="console-log"
          phx-hook="Tail"
          class="px-4 pb-4 text-xs font-mono whitespace-pre-wrap max-h-96 overflow-y-auto"
        >{@console}</pre>
      </details>
    </Layouts.app>
    """
  end

  attr(:entry, :map, required: true)

  defp outcome(assigns) do
    ~H"""
    <span class={[
      "badge badge-xs",
      case @entry.action do
        :mitm -> "badge-info"
        :passthrough -> "badge-ghost"
        :deny -> "badge-error"
        status when is_integer(status) and status < 400 -> "badge-success"
        _failed -> "badge-warning"
      end
    ]}>
      {@entry.action}
    </span>
    """
  end
end
