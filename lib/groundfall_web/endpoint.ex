defmodule GroundfallWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :groundfall

  @session_options [store: :cookie, key: "_groundfall_key", signing_salt: "gnd-session", same_site: "Lax"]

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: [connect_info: [session: @session_options]]
  )

  plug GroundfallWeb.Access

  plug Plug.Static, at: "/", from: :groundfall, gzip: false, only: GroundfallWeb.static_paths()

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json, AshJsonApi.Plug.Parser],
    pass: ["*/*"],
    json_decoder: Jason

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug GroundfallWeb.Router
end
