defmodule GroundfallWeb.DownloadController do
  @moduledoc """
  Files worth having outside the service: the CA certificate guests are
  made to trust, the `gnd` script, and captured bodies.
  """

  use GroundfallWeb, :controller

  alias Groundfall.Policy
  alias Groundfall.Proxy.CA
  alias Groundfall.Proxy.Capture

  @spec ca(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def ca(conn, _params) do
    send_download(conn, {:binary, CA.certificate_pem()},
      filename: "groundfall-ca.pem",
      content_type: "application/x-pem-file"
    )
  end

  @spec gnd(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def gnd(conn, _params) do
    send_download(conn, {:file, Application.app_dir(:groundfall, "priv/gnd")},
      filename: "gnd",
      content_type: "text/plain"
    )
  end

  @doc """
  The body of a captured request or response, as far as it was kept and
  as it was sent: still compressed if it was. Values the policy adds as
  headers are masked, as far as they can be found without unpacking it.
  """
  @spec traffic(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def traffic(conn, %{"id" => id, "part" => part}) when part in ["request", "response"] do
    with {id, ""} <- Integer.parse(id),
         %{} = exchange <- Capture.get(id) do
      body = if part == "request", do: exchange.request_body, else: exchange.response_body
      blanked = Policy.injected_values(exchange.session, URI.parse(exchange.url).host || "")
      send_download(conn, {:binary, Capture.blank(body, blanked)}, filename: "#{exchange.session}-#{id}-#{part}.bin")
    else
      _gone -> send_resp(conn, 404, "no longer kept\n")
    end
  end

  def traffic(conn, _params), do: send_resp(conn, 404, "not found\n")
end
