defmodule GroundfallWeb.SettingsLive do
  @moduledoc """
  The service's settings, the MCP servers every session's agent is
  given, and where the service keeps its things.
  """

  use GroundfallWeb, :live_view

  alias Groundfall.Control
  alias Groundfall.Events
  alias Groundfall.Paths
  alias Groundfall.Proxy.CA
  alias Groundfall.Settings
  alias GroundfallWeb.Errors

  # Shown on the Policy and Templates pages, where they belong.
  @elsewhere [
    :tls,
    :http,
    :other,
    :allow_private_networks,
    :capture_traffic,
    :capture_body_kb,
    :capture_memory_mb,
    :claude_oauth_token,
    :template
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe(:control)
    {:ok, socket |> assign(:page_title, "Settings") |> load()}
  end

  defp load(socket) do
    stored = MapSet.new(Control.list_settings!(), & &1.key)

    settings =
      for {key, {type, default, doc}} <- Enum.sort(Settings.definitions()), key not in @elsewhere do
        %{
          key: Atom.to_string(key),
          type: type,
          doc: doc,
          set?: Atom.to_string(key) in stored,
          value: if(type == :secret, do: "", else: to_string(Settings.get(key) || "")),
          default: to_string(default || "")
        }
      end

    socket
    |> assign(:settings, settings)
    |> assign(:servers, Enum.sort_by(Control.list_mcp_servers!(), & &1.name))
  end

  @impl true
  def handle_event("set", %{"key" => key, "value" => value}, socket) do
    result = if String.trim(value) == "", do: Settings.delete(key), else: Settings.put(key, String.trim(value))

    case result do
      :ok -> {:noreply, socket |> put_flash(:info, "#{key} saved") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, "#{key}: #{message}")}
    end
  end

  def handle_event("unset", %{"key" => key}, socket) do
    Settings.delete(key)
    {:noreply, load(socket)}
  end

  def handle_event("add-server", %{"name" => name, "transport" => transport, "target" => target}, socket)
      when transport in ~w(http sse stdio) do
    case Control.put_mcp_server(server(String.trim(name), transport, String.trim(target))) do
      {:ok, _server} -> {:noreply, load(socket)}
      {:error, error} -> {:noreply, put_flash(socket, :error, "Could not add the server: #{Errors.message(error)}")}
    end
  end

  def handle_event("remove-server", %{"name" => name}, socket) do
    with {:ok, server} <- Control.get_mcp_server(name), do: Control.delete_mcp_server(server)
    {:noreply, load(socket)}
  end

  defp server(name, "stdio", target) do
    [command | args] = String.split(target, ~r/\s+/, trim: true) ++ [""]
    %{name: name, transport: :stdio, command: command, args: Enum.reject(args, &(&1 == ""))}
  end

  defp server(name, transport, target), do: %{name: name, transport: String.to_existing_atom(transport), url: target}

  @impl true
  def handle_info({:control_changed, _resource}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div>
        <h1 class="text-xl font-semibold">Settings</h1>
        <p class="text-sm text-base-content/60">
          Sessions pick these up when they next start. An empty value goes back to the default.
        </p>
      </div>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-3" id="settings">
          <form
            :for={setting <- @settings}
            id={"setting-#{setting.key}"}
            phx-submit="set"
            class="flex flex-wrap items-center gap-2"
          >
            <input type="hidden" name="key" value={setting.key} />
            <label for={"setting-#{setting.key}-value"} class="flex-1 min-w-56 text-sm">
              <span class="font-mono">{setting.key}</span>
              <span :if={setting.set?} class="badge badge-xs badge-primary ml-1">set</span>
              <span class="block text-xs text-base-content/60">{setting.doc}</span>
            </label>
            <input
              type={if setting.type == :secret, do: "password", else: "text"}
              id={"setting-#{setting.key}-value"}
              name="value"
              value={setting.value}
              placeholder={
                cond do
                  setting.type == :secret and setting.set? -> "set; type to replace"
                  setting.default == "" -> "automatic"
                  true -> setting.default
                end
              }
              autocomplete="off"
              class="input input-sm w-56 font-mono"
            />
            <button class="btn btn-sm">Save</button>
            <button
              type="button"
              phx-click="unset"
              phx-value-key={setting.key}
              disabled={!setting.set?}
              class="btn btn-sm btn-ghost"
            >
              Reset
            </button>
          </form>
        </div>
      </section>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-2">
          <h2 class="font-medium">MCP servers</h2>
          <p class="text-xs text-base-content/60">
            Given to the agent in every session. A command runs inside the VM; a URL is reached from
            inside it, so through the proxy, where its credentials can be a header rule.
          </p>
          <table :if={@servers != []} class="table table-sm" id="mcp-servers">
            <tbody>
              <tr :for={server <- @servers} id={"mcp-#{server.name}"}>
                <td class="font-mono w-48">{server.name}</td>
                <td class="w-20"><span class="badge badge-sm badge-ghost">{server.transport}</span></td>
                <td class="font-mono break-all">
                  {if server.transport == :stdio, do: Enum.join([server.command | server.args], " "), else: server.url}
                </td>
                <td class="w-10 text-right">
                  <button
                    phx-click="remove-server"
                    phx-value-name={server.name}
                    class="btn btn-xs btn-ghost btn-square"
                    aria-label={"Remove #{server.name}"}
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
          <form id="mcp-form" phx-submit="add-server" class="flex flex-wrap items-end gap-2">
            <input type="text" name="name" placeholder="name" required autocomplete="off" class="input input-sm w-40 font-mono" />
            <select name="transport" class="select select-sm w-28">
              <option value="http">http</option>
              <option value="sse">sse</option>
              <option value="stdio">command</option>
            </select>
            <input
              type="text"
              name="target"
              placeholder="https://mcp.example.com/mcp, or a command line"
              required
              autocomplete="off"
              class="input input-sm flex-1 min-w-56 font-mono"
            />
            <button class="btn btn-sm">Add server</button>
          </form>
        </div>
      </section>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-2 text-sm">
          <h2 class="font-medium">This service</h2>
          <dl class="grid grid-cols-[10rem_1fr] gap-y-1">
            <dt class="text-base-content/60">Data directory</dt>
            <dd class="font-mono break-all">{Paths.home()}</dd>
            <dt class="text-base-content/60">Control socket</dt>
            <dd class="font-mono break-all">{Paths.control_socket()}</dd>
            <dt class="text-base-content/60">CA certificate</dt>
            <dd class="font-mono break-all">
              {CA.certificate_path()} &middot; <a href={~p"/ca.pem"} class="link" id="ca-download">download</a>
            </dd>
            <dt class="text-base-content/60">Command line</dt>
            <dd><a href={~p"/gnd"} class="link">the <code>gnd</code> script</a></dd>
          </dl>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
