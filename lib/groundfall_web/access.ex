defmodule GroundfallWeb.Access do
  @moduledoc """
  Where the web UI listens and which requests it answers.

  The UI has no login. Whoever can reach its port can open a root shell
  in every session and change the policy, so the address it listens on
  is the access control: loopback unless the `web_bind` setting says
  otherwise, for instance an address on a private overlay network.

  A browser can still be tricked into talking to a loopback service by
  a page that points a name of its own at 127.0.0.1. Requests and
  socket connections are therefore only answered when they name a host
  that is this machine: `localhost`, one of its addresses, its host
  name, or a name listed in the `web_hosts` setting.
  """

  @behaviour Plug

  import Plug.Conn

  alias Groundfall.Paths
  alias Groundfall.Settings

  require Logger

  @doc """
  Starts the endpoint with the listener the settings ask for. If that
  address cannot be listened on the rest of the service still starts,
  without a web UI.
  """
  @spec start_endpoint() :: Supervisor.on_start()
  def start_endpoint() do
    base = [secret_key_base: secret_key_base(), check_origin: {__MODULE__, :allowed_origin?, []}]

    with true <- Application.get_env(:groundfall, :service, true) and Settings.get(:web),
         {:ok, ip} <- bind_address(),
         port = Settings.get(:web_port),
         {:ok, pid} <- start(base ++ [server: true, http: [ip: ip, port: port]]) do
      Logger.info("web UI at http://#{:inet.ntoa(ip)}:#{port}")
      {:ok, pid}
    else
      false ->
        start(base ++ [server: false])

      {:error, reason} ->
        Logger.error("the web UI is off: could not listen on #{Settings.get(:web_bind)}: #{inspect(reason)}")
        start(base ++ [server: false])
    end
  end

  # Whether an endpoint serves is read from the application environment
  # and nowhere else, so that is where the options have to go.
  defp start(options) do
    configured = Application.get_env(:groundfall, GroundfallWeb.Endpoint, [])
    Application.put_env(:groundfall, GroundfallWeb.Endpoint, Keyword.merge(configured, options))
    GroundfallWeb.Endpoint.start_link()
  end

  defp bind_address() do
    Settings.get(:web_bind) |> String.to_charlist() |> :inet.parse_address()
  end

  # Signs the browser session and LiveView tokens. Kept with the rest of
  # the service's state so nothing has to be configured.
  defp secret_key_base() do
    path = Path.join(Paths.home(), "web.secret")

    case File.read(path) do
      {:ok, <<secret::binary-size(64), _rest::binary>>} ->
        secret

      _missing ->
        secret = 48 |> :crypto.strong_rand_bytes() |> Base.url_encode64()
        File.write!(path, secret)
        File.chmod!(path, 0o600)
        secret
    end
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if allowed_host?(conn.host) do
      conn
    else
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(403, """
      groundfall does not answer to the name #{conn.host}.
      If that is this machine, allow it: gnd config set web_hosts #{conn.host}
      """)
      |> halt()
    end
  end

  @doc "Whether a WebSocket connection from a page at `uri` is accepted."
  @spec allowed_origin?(URI.t()) :: boolean()
  def allowed_origin?(%URI{host: host}), do: is_binary(host) and allowed_host?(host)

  @doc "Whether `host`, as a browser named it, is this machine."
  @spec allowed_host?(String.t()) :: boolean()
  def allowed_host?(host) do
    host = host |> String.downcase() |> String.trim_leading("[") |> String.trim_trailing("]")
    host in ["localhost", hostname() | configured_hosts()] or local_address?(host)
  end

  defp hostname() do
    {:ok, name} = :inet.gethostname()
    name |> to_string() |> String.downcase()
  end

  defp configured_hosts() do
    Settings.get(:web_hosts) |> String.downcase() |> String.split([",", " "], trim: true)
  end

  defp local_address?(host) do
    with {:ok, address} <- :inet.parse_address(String.to_charlist(host)),
         {:ok, interfaces} <- :inet.getifaddrs() do
      Enum.any?(interfaces, fn {_name, options} -> address in Keyword.get_values(options, :addr) end)
    else
      _not_an_address -> false
    end
  end
end
