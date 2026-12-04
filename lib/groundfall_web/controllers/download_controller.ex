defmodule GroundfallWeb.DownloadController do
  @moduledoc """
  Files worth having outside the service: the CA certificate guests are
  made to trust, and the `gnd` script.
  """

  use GroundfallWeb, :controller

  alias Groundfall.Proxy.CA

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
end
