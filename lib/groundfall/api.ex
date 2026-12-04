defmodule Groundfall.Api do
  @moduledoc """
  The control socket `gnd` talks to.

  A unix socket in the data directory, which is only accessible to its
  owner: being able to open it is the authorization. There is one
  endpoint, `POST /cli`, taking the command line as `a[]` parameters and
  answering in plain text, so that the `gnd` script needs nothing but
  `curl` and holds no logic of its own (see `Groundfall.Cli`).

  The response is streamed. Lines starting with `@` are for the script:
  `@log <text>` is progress for stderr, and the last line is either
  `@exec <path>`, a program to replace itself with, or `@exit <status>`.
  """

  @behaviour Plug

  import Plug.Conn

  alias Groundfall.Cli

  @doc false
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(_opts) do
    path = Groundfall.Paths.control_socket()
    File.rm(path)

    Supervisor.child_spec(
      {Bandit, plug: __MODULE__, ip: {:local, path}, port: 0, startup_log: false},
      id: __MODULE__
    )
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{method: "POST", path_info: ["cli"]} = conn, _opts) do
    conn = conn |> fetch_query_params() |> Plug.Parsers.call(Plug.Parsers.init(parsers: [:urlencoded]))
    args = List.wrap(conn.body_params["a"])
    conn = conn |> put_resp_content_type("text/plain") |> send_chunked(200)
    Process.put(:groundfall_api_conn, conn)

    final =
      case Cli.run(args, &log/1) do
        {:ok, output} -> [output, "@exit 0\n"]
        {:exec, path} -> "@exec #{path}\n"
        {:error, message} -> "gnd: #{message}\n@exit 1\n"
      end

    {:ok, conn} = chunk(Process.get(:groundfall_api_conn), final)
    conn
  end

  def call(conn, _opts), do: send_resp(conn, 404, "not found\n")

  defp log(text) do
    with {:ok, conn} <- chunk(Process.get(:groundfall_api_conn), "@log #{text}\n") do
      Process.put(:groundfall_api_conn, conn)
    end

    :ok
  end
end
