defmodule GroundfallWeb.PolicyLive do
  @moduledoc """
  Everything the proxy is told: the per-kind defaults, the host rules
  that override them, the headers it adds, and whether it keeps whole
  exchanges for the Traffic page.
  """

  use GroundfallWeb, :live_view

  alias Groundfall.Control
  alias Groundfall.Events
  alias Groundfall.Policy
  alias Groundfall.Proxy.CA
  alias Groundfall.Settings
  alias GroundfallWeb.Errors

  @kinds [
    tls: "TLS connections",
    http: "Plain HTTP connections",
    other: "Any other TCP connection"
  ]

  @limits [
    capture_body_kb: "Body kept per request and per response, in kB",
    capture_memory_mb: "Memory for captured traffic before the oldest is dropped, in MB"
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe(:control)

    {:ok,
     socket
     |> assign(:page_title, "Policy")
     |> assign(:kinds, @kinds)
     |> assign(:limits, @limits)
     |> assign(:ca_path, CA.certificate_path())
     |> load()}
  end

  defp load(socket) do
    socket
    |> assign(:defaults, Map.new(@kinds, fn {kind, _label} -> {kind, Settings.get(kind)} end))
    |> assign(:private?, Settings.get(:allow_private_networks))
    |> assign(:rules, Enum.sort_by(Control.list_rules!(), & &1.host))
    |> assign(:headers, Enum.sort_by(Control.list_header_rules!(), &{&1.host, &1.header}))
    |> assign(:agent_headers, Policy.agent_header_rules())
    |> assign(:token?, Settings.get(:claude_oauth_token) != nil)
    |> assign(:capturing?, Settings.get(:capture_traffic))
    |> assign(:limit_values, Map.new(@limits, fn {key, _label} -> {key, Settings.get(key)} end))
  end

  @impl true
  def handle_event("set-default", %{"kind" => kind, "action" => action}, socket) when kind in ~w(tls http other),
    do: {:noreply, setting(socket, kind, action)}

  def handle_event("set-private", params, socket),
    do: {:noreply, setting(socket, "allow_private_networks", to_string(params["allow"] == "true"))}

  def handle_event("set-capture", params, socket),
    do: {:noreply, setting(socket, "capture_traffic", to_string(params["on"] == "true"))}

  def handle_event("set-limit", %{"key" => key, "value" => value}, socket)
      when key in ~w(capture_body_kb capture_memory_mb) do
    case String.trim(value) do
      "" ->
        Settings.delete(key)
        {:noreply, load(socket)}

      value ->
        {:noreply, setting(socket, key, value)}
    end
  end

  def handle_event("set-token", %{"token" => token}, socket) do
    case String.trim(token) do
      "" -> {:noreply, socket}
      token -> {:noreply, setting(socket, "claude_oauth_token", token)}
    end
  end

  def handle_event("clear-token", _params, socket) do
    Settings.delete("claude_oauth_token")
    {:noreply, load(socket)}
  end

  def handle_event("add-rule", %{"host" => host, "action" => action}, socket)
      when action in ~w(mitm passthrough deny) do
    case Control.put_rule(host |> String.trim() |> String.downcase(), String.to_existing_atom(action)) do
      {:ok, _rule} -> {:noreply, load(socket)}
      {:error, error} -> {:noreply, put_flash(socket, :error, "Could not add the rule: #{Errors.message(error)}")}
    end
  end

  def handle_event("set-rule", %{"host" => host, "action" => action}, socket)
      when action in ~w(mitm passthrough deny) do
    case Control.put_rule(host, String.to_existing_atom(action)) do
      {:ok, _rule} -> {:noreply, load(socket)}
      {:error, error} -> {:noreply, put_flash(socket, :error, "Could not change the rule: #{Errors.message(error)}")}
    end
  end

  def handle_event("remove-rule", %{"host" => host}, socket) do
    with {:ok, rule} <- Control.get_rule(host), do: Control.delete_rule(rule)
    {:noreply, load(socket)}
  end

  def handle_event("add-header", %{"host" => host, "header" => header, "value" => value}, socket) do
    host = host |> String.trim() |> String.downcase()
    header = header |> String.trim() |> String.downcase()

    case Control.put_header_rule(host, header, value) do
      {:ok, _rule} -> {:noreply, load(socket)}
      {:error, error} -> {:noreply, put_flash(socket, :error, "Could not add the header: #{Errors.message(error)}")}
    end
  end

  def handle_event("remove-header", %{"host" => host, "header" => header}, socket) do
    case Enum.find(socket.assigns.headers, &(&1.host == host and &1.header == header)) do
      nil -> :ok
      rule -> Control.delete_header_rule(rule)
    end

    {:noreply, load(socket)}
  end

  defp setting(socket, name, value) do
    case Settings.put(name, value) do
      :ok -> load(socket)
      {:error, message} -> put_flash(socket, :error, message)
    end
  end

  @impl true
  def handle_info({:control_changed, _resource}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div>
        <h1 class="text-xl font-semibold">Policy</h1>
        <p class="text-sm text-base-content/60">
          Every connection a guest opens ends at the service, which decides here what becomes of it.
          Changes apply to new connections at once, in every session. Intercepted connections are
          served certificates from groundfall's own CA, which guests trust:
          <span class="font-mono break-all">{@ca_path}</span>
          (<a href={~p"/ca.pem"} class="link" id="policy-ca-download">download</a>).
        </p>
      </div>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-3">
          <h2 class="font-medium">When no rule matches</h2>
          <form
            :for={{kind, label} <- @kinds}
            id={"default-#{kind}"}
            phx-change="set-default"
            class="flex items-center gap-3"
          >
            <input type="hidden" name="kind" value={kind} />
            <span class="flex-1 text-sm">{label}</span>
            <select name="action" class="select select-sm w-40" id={"default-#{kind}-action"}>
              <option :for={action <- actions(kind)} value={action} selected={action == @defaults[kind]}>
                {action_label(action)}
              </option>
            </select>
          </form>
          <form id="private-networks" phx-change="set-private" class="flex items-center gap-3">
            <span class="flex-1 text-sm">
              Let guests reach private and loopback addresses
              <span class="block text-xs text-base-content/60">
                Off keeps them away from this machine's own services and its local network.
              </span>
            </span>
            <input type="hidden" name="allow" value="false" />
            <input type="checkbox" name="allow" value="true" checked={@private?} class="toggle toggle-sm" />
          </form>
        </div>
      </section>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-2">
          <h2 class="font-medium">Host rules</h2>
          <p class="text-xs text-base-content/60">
            <code>*</code> stands for any run of characters; the longest matching pattern wins.
            A denied host does not resolve.
          </p>
          <table :if={@rules != []} class="table table-sm" id="rules">
            <tbody>
              <tr :for={{rule, index} <- Enum.with_index(@rules)} id={"rule-#{rule.host}"}>
                <td class="font-mono break-all">{rule.host}</td>
                <td class="w-44">
                  <form id={"rule-action-#{index}"} phx-change="set-rule">
                    <input type="hidden" name="host" value={rule.host} />
                    <select
                      name="action"
                      class={["select select-sm w-40", action_class(rule.action)]}
                      aria-label={"What to do with #{rule.host}"}
                    >
                      <option :for={action <- [:deny, :mitm, :passthrough]} value={action} selected={action == rule.action}>
                        {action_label(action)}
                      </option>
                    </select>
                  </form>
                </td>
                <td class="w-10 text-right">
                  <button
                    phx-click="remove-rule"
                    phx-value-host={rule.host}
                    class="btn btn-xs btn-ghost btn-square"
                    aria-label={"Remove the rule for #{rule.host}"}
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
          <form id="rule-form" phx-submit="add-rule" class="flex flex-wrap items-end gap-2">
            <input
              type="text"
              name="host"
              placeholder="*.example.com"
              required
              autocomplete="off"
              class="input input-sm flex-1 min-w-48 font-mono"
            />
            <select name="action" class="select select-sm w-40">
              <option :for={action <- [:deny, :mitm, :passthrough]} value={action}>{action_label(action)}</option>
            </select>
            <button class="btn btn-sm">Add rule</button>
          </form>
        </div>
      </section>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-2">
          <h2 class="font-medium">Headers added by the proxy</h2>
          <p class="text-xs text-base-content/60">
            Set on intercepted requests to a host after they have left the guest, replacing whatever
            the guest sent. This is how a credential is used by a session without being in it.
            Adding the same host and header again replaces the value.
          </p>
          <table :if={@headers != [] or @agent_headers != []} class="table table-sm" id="headers">
            <tbody>
              <tr :for={{host, header} <- @agent_headers} id={"agent-header-#{host}-#{header}"}>
                <td class="font-mono break-all">{host}</td>
                <td class="font-mono">{header}</td>
                <td class="text-base-content/60">from the Claude Code token below</td>
                <td class="w-10"></td>
              </tr>
              <tr :for={rule <- @headers} id={"header-#{rule.host}-#{rule.header}"}>
                <td class="font-mono break-all">{rule.host}</td>
                <td class="font-mono">{rule.header}</td>
                <td class="text-base-content/60">value hidden</td>
                <td class="w-10 text-right">
                  <button
                    phx-click="remove-header"
                    phx-value-host={rule.host}
                    phx-value-header={rule.header}
                    class="btn btn-xs btn-ghost btn-square"
                    aria-label={"Remove #{rule.header} for #{rule.host}"}
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
          <form id="header-form" phx-submit="add-header" class="flex flex-wrap items-end gap-2">
            <input
              type="text"
              name="host"
              placeholder="api.example.com"
              required
              autocomplete="off"
              class="input input-sm flex-1 min-w-40 font-mono"
            />
            <input
              type="text"
              name="header"
              placeholder="authorization"
              required
              autocomplete="off"
              class="input input-sm w-44 font-mono"
            />
            <input
              type="password"
              name="value"
              placeholder="value"
              required
              autocomplete="off"
              class="input input-sm flex-1 min-w-40 font-mono"
            />
            <button class="btn btn-sm">Add header</button>
          </form>
          <form id="claude-token-form" phx-submit="set-token" class="flex flex-wrap items-center gap-2 pt-2">
            <label for="claude-token" class="flex-1 min-w-56 text-sm">
              Claude Code token
              <span :if={@token?} class="badge badge-xs badge-primary ml-1">set</span>
              <span class="block text-xs text-base-content/60">
                From <code>claude setup-token</code>. Sessions started afterwards get a placeholder,
                and the proxy puts the real token on their requests to the API.
              </span>
            </label>
            <input
              type="password"
              id="claude-token"
              name="token"
              placeholder={if @token?, do: "set; type to replace", else: "not set"}
              autocomplete="off"
              class="input input-sm w-56 font-mono"
            />
            <button class="btn btn-sm">Save</button>
            <button
              type="button"
              id="clear-token"
              phx-click="clear-token"
              disabled={!@token?}
              class="btn btn-sm btn-ghost"
            >
              Clear
            </button>
          </form>
        </div>
      </section>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-3">
          <h2 class="font-medium">Traffic capture</h2>
          <form id="capture-form" phx-change="set-capture" class="flex items-center gap-3">
            <span class="flex-1 text-sm">
              Keep whole requests and responses of intercepted connections
              <span class="block text-xs text-base-content/60">
                In memory, for the <.link navigate={~p"/traffic"} class="link">Traffic</.link>
                page. Values of the headers above are never kept; anything else a guest sends is,
                credentials of its own included.
              </span>
            </span>
            <input type="hidden" name="on" value="false" />
            <input type="checkbox" name="on" value="true" checked={@capturing?} class="toggle toggle-sm" />
          </form>
          <form
            :for={{key, label} <- @limits}
            id={"limit-#{key}"}
            phx-submit="set-limit"
            class="flex flex-wrap items-center gap-2"
          >
            <input type="hidden" name="key" value={key} />
            <label for={"limit-#{key}-value"} class="flex-1 min-w-56 text-sm">{label}</label>
            <input
              type="text"
              inputmode="numeric"
              id={"limit-#{key}-value"}
              name="value"
              value={@limit_values[key]}
              autocomplete="off"
              class="input input-sm w-28 font-mono"
            />
            <button class="btn btn-sm">Save</button>
          </form>
        </div>
      </section>
    </Layouts.app>
    """
  end

  # Only TLS and HTTP can be opened up; for anything else the choice is
  # to let it through or not.
  defp actions(:other), do: [:passthrough, :deny]
  defp actions(_kind), do: [:mitm, :passthrough, :deny]

  defp action_label(:mitm), do: "intercept"
  defp action_label(:passthrough), do: "pass through"
  defp action_label(:deny), do: "deny"

  defp action_class(:mitm), do: "text-info"
  defp action_class(:passthrough), do: nil
  defp action_class(:deny), do: "text-error"
end
