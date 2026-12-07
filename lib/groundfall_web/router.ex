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

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :mcp do
    plug GroundfallWeb.RequireMcpRecordKey
  end

  # The control plane for programs: an MCP endpoint for agents, and
  # JSON:API with its OpenAPI description. Like the pages, they rely on
  # where the service listens for who may call them.
  scope "/mcp" do
    pipe_through :mcp

    forward "/", AshAi.Mcp.Router,
      tools: [
        :list_sessions,
        :launch_session,
        :start_session,
        :stop_session,
        :remove_session,
        :session_activity,
        :list_templates,
        :put_template,
        :delete_template,
        :list_rules,
        :put_rule,
        :delete_rule
      ],
      protocol_version_statement: "2024-11-05",
      otp_app: :groundfall
  end

  scope "/api/json" do
    pipe_through :api

    forward "/swaggerui", OpenApiSpex.Plug.SwaggerUI, path: "/api/json/open_api", default_model_expand_depth: 4
    forward "/", GroundfallWeb.AshJsonApiRouter
  end

  scope "/", GroundfallWeb do
    pipe_through :browser

    live("/", SessionLive.Index)
    live("/sessions/:name", SessionLive.Show)
    live("/sessions/:name/terminal", TerminalLive)
    live("/templates", TemplateLive)
    live("/templates/:name", TemplateLive)
    live("/traffic", TrafficLive)
    live("/policy", PolicyLive)
    live("/settings", SettingsLive)

    get "/ca.pem", DownloadController, :ca
    get "/gnd", DownloadController, :gnd
    get "/traffic/:id/:part", DownloadController, :traffic
  end
end
