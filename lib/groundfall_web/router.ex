defmodule GroundfallWeb.Router do
  use GroundfallWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {GroundfallWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  scope "/", GroundfallWeb do
    pipe_through :browser

    live("/", SessionLive.Index)
    live("/sessions/:name", SessionLive.Show)
    live("/sessions/:name/terminal", TerminalLive)
    live("/templates", TemplateLive)
    live("/templates/:name", TemplateLive)
    live("/policy", PolicyLive)
    live("/settings", SettingsLive)

    get "/ca.pem", DownloadController, :ca
    get "/gnd", DownloadController, :gnd
  end
end
