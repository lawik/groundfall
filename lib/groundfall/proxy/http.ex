defmodule Groundfall.Proxy.Http do
  @moduledoc """
  The intercepting HTTP proxy guests' web traffic ends up in.

  By the time a request gets here, TLS has been terminated with a
  certificate from `Groundfall.Proxy.CA`, so it is plain HTTP: this plug
  looks up which guest connection it came from, lets the policy change
  it, and replays it to the real host over a fresh, properly verified
  TLS connection. Bodies are streamed in both directions, so server-sent
  events and large transfers pass through as they happen.

  Not handled yet: WebSocket upgrades and anything else that takes over
  the connection. Hosts that need those can be set to `passthrough`.
  """

  @behaviour Plug

  import Plug.Conn

  alias Groundfall.Activity
  alias Groundfall.Policy
  alias Groundfall.Proxy.Flows
  alias Groundfall.Settings

  require Logger

  @hop_by_hop ~w(connection keep-alive proxy-authenticate proxy-authorization proxy-connection te trailer transfer-encoding upgrade host)
  @bodyless_methods ~w(GET HEAD DELETE OPTIONS)
  @receive_timeout :timer.minutes(30)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    %{port: port} = get_peer_data(conn)

    case Flows.lookup(port) do
      nil -> send_resp(conn, 403, "groundfall: this listener only serves guest connections\n")
      flow -> forward(conn, flow)
    end
  end

  defp forward(conn, flow) do
    host = flow.host || conn.host

    if reachable?(host, flow.dst_port) do
      relay(conn, flow, host)
    else
      Logger.warning("#{flow.session}: refused #{conn.method} to #{host}, a private address")

      Activity.record(
        flow.session,
        :request,
        403,
        "#{conn.method} #{host}#{conn.request_path} refused: private address"
      )

      send_resp(conn, 403, "groundfall: #{host} is on a private network\n")
    end
  end

  # The name comes from the guest, and the request is made from the
  # host: without this check `Host: localhost` would be a way into the
  # host's own services. The name is resolved again when connecting, so
  # a resolver that changes its answer in between can still get past.
  # The service's own web UI and API stay out of reach even when
  # private networks are allowed.
  defp reachable?(host, port) do
    case :inet.getaddr(String.to_charlist(host), :inet) do
      {:ok, address} ->
        not Groundfall.Net.control_plane?(address, port) and
          (Settings.get(:allow_private_networks) or not Groundfall.Net.private?(address))

      {:error, _unresolvable} ->
        true
    end
  end

  defp relay(conn, flow, host) do
    scheme = if flow.kind == :tls, do: "https", else: "http"
    query = if conn.query_string == "", do: "", else: "?" <> conn.query_string
    url = "#{scheme}://#{host}:#{flow.dst_port}#{conn.request_path}#{query}"

    headers =
      conn.req_headers
      |> Enum.reject(fn {name, _value} -> name in @hop_by_hop end)
      |> Policy.apply_headers(flow.session, host)

    Process.put(:groundfall_conn, conn)
    request = Finch.build(conn.method, url, headers, request_body(conn))

    result =
      Finch.stream_while(request, Groundfall.Finch, {:pending, nil}, &respond/2, receive_timeout: @receive_timeout)

    conn = Process.delete(:groundfall_conn)

    case result do
      {:ok, {:sent, status}} ->
        Logger.info("#{flow.session}: #{conn.method} #{url} -> #{status}")
        Activity.record(flow.session, :request, status, "#{conn.method} #{scheme}://#{host}#{conn.request_path}")
        conn

      {:ok, {:pending, _status}} ->
        send_resp(conn, 502, "groundfall: upstream sent no response\n")

      {:error, error, {:pending, _status}} ->
        Logger.warning("#{flow.session}: #{conn.method} #{url} failed: #{Exception.message(error)}")
        Activity.record(flow.session, :request, 502, "#{conn.method} #{scheme}://#{host}#{conn.request_path} failed")
        send_resp(conn, 502, "groundfall: #{Exception.message(error)}\n")

      {:error, _error, {:sent, _status}} ->
        conn
    end
  end

  defp request_body(conn) do
    has_body? =
      get_req_header(conn, "content-length") not in [[], ["0"]] or get_req_header(conn, "transfer-encoding") != []

    if conn.method in @bodyless_methods and not has_body? do
      nil
    else
      {:stream, Stream.resource(fn -> :more end, &read_chunk/1, fn _done -> :ok end)}
    end
  end

  # Finch consumes the request body in this process, so the connection
  # being read from can be threaded through the process dictionary.
  defp read_chunk(:done), do: {:halt, :done}

  defp read_chunk(:more) do
    case read_body(Process.get(:groundfall_conn), length: 262_144, read_length: 262_144) do
      {:ok, data, conn} ->
        Process.put(:groundfall_conn, conn)
        {[data], :done}

      {:more, data, conn} ->
        Process.put(:groundfall_conn, conn)
        {[data], :more}

      {:error, _reason} ->
        {:halt, :done}
    end
  end

  defp respond({:status, status}, {:pending, _previous}), do: {:cont, {:pending, status}}

  defp respond({:headers, headers}, {:pending, status}) do
    conn = Process.get(:groundfall_conn)
    headers = Enum.reject(headers, fn {name, _value} -> name in @hop_by_hop or name == "content-length" end)
    conn = %{conn | resp_headers: headers}

    conn =
      if conn.method == "HEAD" or status in [204, 304] do
        send_resp(conn, status, "")
      else
        send_chunked(conn, status)
      end

    Process.put(:groundfall_conn, conn)
    {:cont, {:sent, status}}
  end

  defp respond({:data, data}, {:sent, _status} = acc) do
    conn = Process.get(:groundfall_conn)

    if conn.state == :chunked do
      case chunk(conn, data) do
        {:ok, conn} ->
          Process.put(:groundfall_conn, conn)
          {:cont, acc}

        {:error, _closed} ->
          {:halt, acc}
      end
    else
      {:cont, acc}
    end
  end

  defp respond(_other, acc), do: {:cont, acc}
end
