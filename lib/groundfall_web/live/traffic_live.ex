defmodule GroundfallWeb.TrafficLive do
  @moduledoc """
  Intercepted traffic in full: each request the proxy relayed while
  capture was on, with its headers and body and the response that came
  back, as it happens. See `Groundfall.Proxy.Capture`.
  """

  use GroundfallWeb, :live_view

  alias Groundfall.Events
  alias Groundfall.Policy
  alias Groundfall.Proxy.Capture
  alias Groundfall.Sessions
  alias Groundfall.Settings
  alias GroundfallWeb.Units

  @shown 500
  # Beyond this a body is only offered as a download, since the page
  # would otherwise carry megabytes of text.
  @text_shown 262_144

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Events.subscribe(:traffic)
      Events.subscribe(:control)
    end

    {:ok,
     socket
     |> assign(:page_title, "Traffic")
     |> assign(:filter, :unset)
     |> assign(:selected, nil)
     |> stream_configure(:exchanges, dom_id: &"exchange-#{&1.id}")
     |> load_settings()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filter = if params["session"] in [nil, ""], do: nil, else: params["session"]
    socket = if filter == socket.assigns.filter, do: socket, else: socket |> assign(:filter, filter) |> list_exchanges()
    {:noreply, assign(socket, :selected, params["id"] |> parse_id() |> select())}
  end

  defp load_settings(socket) do
    socket
    |> assign(:capturing?, Capture.enabled?())
    |> assign(:memory_limit, Settings.get(:capture_memory_mb) * 1_048_576)
    |> assign(:sessions, Enum.map(Sessions.list(), & &1.name))
  end

  defp list_exchanges(socket) do
    exchanges = Capture.list(socket.assigns.filter, @shown)

    socket
    |> assign(:empty?, exchanges == [])
    |> assign(:stats, Capture.stats())
    |> stream(:exchanges, exchanges, reset: true)
  end

  defp parse_id(nil), do: nil

  defp parse_id(id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _other -> nil
    end
  end

  defp select(nil), do: nil

  defp select(id) do
    case Capture.get(id) do
      nil ->
        :gone

      exchange ->
        # Bodies were blanked as they were kept, but a compressed one only
        # shows what it holds once it is unpacked here.
        blanked = Policy.injected_values(exchange.session, URI.parse(exchange.url).host || "")

        %{
          exchange: exchange,
          request: shown(exchange.request_headers, exchange.request_body, exchange.request_size, blanked),
          response: shown(exchange.response_headers, exchange.response_body, exchange.response_size, blanked)
        }
    end
  end

  defp shown(_headers, "", 0, _blanked), do: :empty

  defp shown(headers, body, size, blanked) do
    case Capture.readable(headers, body, size, blanked) do
      {:text, text, notes} when byte_size(text) > @text_shown ->
        {:text, binary_slice(text, 0, @text_shown) |> String.replace_invalid(),
         notes ++ ["showing the first #{Units.bytes(@text_shown)}; download it for the rest"]}

      readable ->
        readable
    end
  end

  @impl true
  def handle_event("capture", params, socket) do
    case Settings.put("capture_traffic", to_string(params["on"] == "true")) do
      :ok -> {:noreply, load_settings(socket)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("filter", %{"session" => session}, socket),
    do: {:noreply, push_patch(socket, to: traffic_path(session, nil))}

  def handle_event("clear", _params, socket) do
    Capture.clear(socket.assigns.filter)
    {:noreply, socket |> assign(:selected, nil) |> list_exchanges()}
  end

  @impl true
  def handle_info({:traffic, summary}, socket) do
    if socket.assigns.filter in [nil, summary.session] do
      socket =
        socket
        |> assign(:empty?, false)
        |> assign(:stats, Capture.stats())
        |> stream_insert(:exchanges, summary, at: 0, limit: @shown)

      {:noreply, refresh_selected(socket, summary)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:traffic_cleared, session}, socket) do
    if session in [nil, socket.assigns.filter] or socket.assigns.filter == nil,
      do: {:noreply, socket |> assign(:selected, socket.assigns.selected |> refreshed()) |> list_exchanges()},
      else: {:noreply, socket}
  end

  def handle_info({:control_changed, _resource}, socket), do: {:noreply, load_settings(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  # An exchange that was open when it was picked is shown again once it
  # has finished.
  defp refresh_selected(%{assigns: %{selected: %{exchange: %{id: id}}}} = socket, %{id: id}),
    do: assign(socket, :selected, select(id))

  defp refresh_selected(socket, _summary), do: socket

  defp refreshed(%{exchange: %{id: id}}), do: select(id)
  defp refreshed(other), do: other

  defp traffic_path(session, id) do
    query = Enum.reject([session: session, id: id], fn {_key, value} -> value in [nil, ""] end)
    if query == [], do: ~p"/traffic", else: ~p"/traffic?#{query}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} wide>
      <div class="flex flex-wrap items-start gap-3">
        <div class="flex-1 min-w-64">
          <h1 class="text-xl font-semibold">Traffic</h1>
          <p class="text-sm text-base-content/60">
            Whole requests and responses of intercepted connections, kept in memory while capture is
            on. Values of headers the proxy adds are not kept. Limits are on the
            <.link navigate={~p"/policy"} class="link">Policy</.link>
            page.
          </p>
        </div>
        <form id="capture-toggle" phx-change="capture" class="flex items-center gap-2">
          <input type="hidden" name="on" value="false" />
          <label class="flex items-center gap-2 text-sm cursor-pointer">
            <input type="checkbox" name="on" value="true" checked={@capturing?} class="toggle toggle-sm toggle-primary" />
            Capture
          </label>
        </form>
      </div>

      <div class="flex flex-wrap items-center gap-3 text-sm">
        <form id="traffic-filter" phx-change="filter">
          <select name="session" class="select select-sm w-48" aria-label="Session">
            <option value="">All sessions</option>
            <option :for={name <- @sessions} value={name} selected={name == @filter}>{name}</option>
          </select>
        </form>
        <span class="text-base-content/60 tabular-nums" id="traffic-stats">
          {@stats.count} kept &middot; {Units.bytes(@stats.bytes)} of {Units.bytes(@memory_limit)}
        </span>
        <span class="flex-1"></span>
        <button
          id="clear-traffic"
          phx-click="clear"
          class="btn btn-sm btn-ghost"
          disabled={@empty?}
          data-confirm={if @filter, do: "Drop what was captured for #{@filter}?", else: "Drop everything captured?"}
        >
          <.icon name="hero-trash" class="size-4" /> Clear
        </button>
      </div>

      <p :if={@empty?} id="no-traffic" class="text-sm text-base-content/60">
        <%= if @capturing? do %>
          Capture is on; requests will show here as guests make them.
        <% else %>
          Nothing captured. Turn capture on to keep the requests guests make from now on.
        <% end %>
      </p>

      <div class={["grid gap-4", @selected && "lg:grid-cols-2"]}>
        <div class="card border border-base-300 bg-base-100 min-w-0">
          <div class="max-h-[70vh] overflow-y-auto">
            <table class="table table-xs">
              <tbody id="exchanges" phx-update="stream">
                <tr
                  :for={{id, exchange} <- @streams.exchanges}
                  id={id}
                  phx-click={JS.patch(traffic_path(@filter, exchange.id))}
                  class="cursor-pointer hover:bg-base-200"
                >
                  <td class="w-16 tabular-nums text-base-content/60">{Calendar.strftime(exchange.at, "%H:%M:%S")}</td>
                  <td :if={!@filter} class="w-28 font-mono truncate max-w-28">{exchange.session}</td>
                  <td class="w-16"><.status exchange={exchange} /></td>
                  <td class="font-mono break-all">
                    <span class="font-semibold">{exchange.method}</span> {exchange.url}
                  </td>
                  <td class="w-16 text-right tabular-nums text-base-content/60">
                    {if exchange.state == :done, do: Units.bytes(exchange.response_size)}
                  </td>
                  <td class="w-16 text-right tabular-nums text-base-content/60">
                    {if exchange.duration_ms, do: "#{exchange.duration_ms} ms"}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <.exchange :if={@selected} selected={@selected} close={traffic_path(@filter, nil)} />
      </div>
    </Layouts.app>
    """
  end

  attr(:exchange, :map, required: true)

  defp status(assigns) do
    ~H"""
    <span
      :if={@exchange.state == :pending}
      class="badge badge-xs badge-ghost gap-1"
      title="the response has not ended yet"
    >
      <span class="loading loading-spinner loading-xs"></span>
    </span>
    <span
      :if={@exchange.state == :done}
      title={@exchange.error}
      class={[
        "badge badge-xs",
        cond do
          @exchange.error -> "badge-warning"
          @exchange.status < 400 -> "badge-success"
          true -> "badge-error"
        end
      ]}
    >
      {@exchange.status}
    </span>
    """
  end

  attr(:selected, :any, required: true)
  attr(:close, :string, required: true)

  defp exchange(%{selected: :gone} = assigns) do
    ~H"""
    <div id="exchange" class="card border border-base-300 bg-base-100">
      <div class="card-body p-4 text-sm text-base-content/60">
        That exchange is no longer kept.
        <.link patch={@close} class="link">Close</.link>
      </div>
    </div>
    """
  end

  defp exchange(assigns) do
    assigns = assign(assigns, :x, assigns.selected.exchange)

    ~H"""
    <div id="exchange" class="card border border-base-300 bg-base-100 min-w-0">
      <div class="card-body p-4 gap-3">
        <div class="flex items-start gap-2">
          <div class="flex-1 min-w-0">
            <h2 class="font-mono text-sm break-all">
              <span class="font-semibold">{@x.method}</span> {@x.url}
            </h2>
            <p class="text-xs text-base-content/60">
              {@x.session} &middot; {Calendar.strftime(@x.at, "%Y-%m-%d %H:%M:%S")} UTC
              <span :if={@x.duration_ms}>&middot; {@x.duration_ms} ms</span>
              <span :if={@x.state == :pending}>&middot; response still open</span>
            </p>
            <p :if={@x.error} class="text-xs text-warning">{@x.error}</p>
          </div>
          <.link patch={@close} class="btn btn-xs btn-ghost btn-square" aria-label="Close">
            <.icon name="hero-x-mark" class="size-4" />
          </.link>
        </div>

        <.part
          title="Request"
          id="request"
          headers={@x.request_headers}
          injected={@x.injected}
          body={@selected.request}
          size={@x.request_size}
          download={~p"/traffic/#{@x.id}/request"}
        />
        <.part
          title={if @x.status, do: "Response #{@x.status}", else: "Response"}
          id="response"
          headers={@x.response_headers}
          injected={[]}
          body={@selected.response}
          size={@x.response_size}
          download={~p"/traffic/#{@x.id}/response"}
        />
      </div>
    </div>
    """
  end

  attr(:title, :string, required: true)
  attr(:id, :string, required: true)
  attr(:headers, :list, required: true)
  attr(:injected, :list, required: true)
  attr(:body, :any, required: true)
  attr(:size, :integer, required: true)
  attr(:download, :string, required: true)

  defp part(assigns) do
    ~H"""
    <section id={@id} class="flex flex-col gap-1 min-w-0">
      <h3 class="text-sm font-medium">{@title}</h3>
      <table :if={@headers != []} class="table table-xs">
        <tbody>
          <tr :for={{name, value} <- @headers}>
            <td class="font-mono w-48 align-top text-base-content/70">{name}</td>
            <td class="font-mono break-all">
              <span :if={name in @injected} class="badge badge-xs badge-info mr-1">added by groundfall</span>
              {value}
            </td>
          </tr>
        </tbody>
      </table>
      <%= case @body do %>
        <% :empty -> %>
          <p class="text-xs text-base-content/60">No body.</p>
        <% {:text, text, notes} -> %>
          <.body_notes notes={notes} size={@size} download={@download} />
          <pre class="text-xs font-mono whitespace-pre-wrap break-all max-h-[50vh] overflow-y-auto bg-base-200 rounded p-2">{text}</pre>
        <% {:binary, notes} -> %>
          <.body_notes notes={["binary" | notes]} size={@size} download={@download} />
      <% end %>
    </section>
    """
  end

  attr(:notes, :list, required: true)
  attr(:size, :integer, required: true)
  attr(:download, :string, required: true)

  defp body_notes(assigns) do
    ~H"""
    <p class="text-xs text-base-content/60">
      {Units.bytes(@size)}<span :for={note <- @notes}> &middot; {note}</span>
      &middot; <a href={@download} class="link">download as sent</a>
    </p>
    """
  end
end
