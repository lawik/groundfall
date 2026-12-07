defmodule GroundfallWeb.WebTest do
  @moduledoc """
  The web UI over the control plane. Nothing here boots a VM: sessions
  are records, and the terminal page is only checked up to the point
  where it would start one.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]
  import Phoenix.LiveViewTest

  alias Groundfall.Activity
  alias Groundfall.Control
  alias Groundfall.Policy
  alias Groundfall.Proxy.Capture
  alias Groundfall.Settings
  alias Groundfall.Templates
  alias GroundfallWeb.Access

  @endpoint GroundfallWeb.Endpoint

  setup do
    for list <- [
          &Control.list_rules!/0,
          &Control.list_header_rules!/0,
          &Control.list_mcp_servers!/0,
          &Control.list_settings!/0,
          &Control.list_templates!/0,
          &Control.list_template_vars!/0,
          &Control.list_sessions!/0
        ],
        record <- list.() do
      Ash.destroy!(record)
    end

    Settings.reload()
    Policy.reload()
    {:ok, conn: %{build_conn() | host: "localhost"}}
  end

  defp session(name) do
    Control.create_session!(%{name: name, agent: "claude", image: "alpine", template: "default", disk_gb: 10})
  end

  test "only answers to names that are this machine", %{conn: conn} do
    assert Access.allowed_host?("localhost")
    assert Access.allowed_host?("127.0.0.1")
    assert Access.allowed_host?("[::1]")
    refute Access.allowed_host?("rebound.example.com")
    refute Access.allowed_host?("192.0.2.1")

    conn = get(%{conn | host: "rebound.example.com"}, "/")
    assert conn.status == 403
    assert conn.resp_body =~ "gnd config set web_hosts rebound.example.com"

    :ok = Settings.put("web_hosts", "desk.example.net, rebound.example.com")
    assert Access.allowed_host?("Rebound.Example.com")
    assert Access.allowed_origin?(URI.parse("https://desk.example.net:4455"))
    refute Access.allowed_origin?(URI.parse("https://other.example.net"))
  end

  test "sessions: listed, and following changes made elsewhere", %{conn: conn} do
    {:ok, view, html} = live(conn, "/")
    assert html =~ "No sessions yet"

    session("work")
    assert render(view) =~ "session-work"
    assert has_element?(view, "#session-work", "stopped")
    assert has_element?(view, "#start-work")
    assert has_element?(view, "#terminal-work")
    assert has_element?(view, "#session-template option[selected]", "default")

    assert view |> form("#create-session", %{name: "Not Valid"}) |> render_submit() =~ "lowercase letters"
    assert view |> form("#create-session", %{name: "work"}) |> render_submit() =~ "work already exists"

    Ash.destroy!(Control.get_session!("work"))
    refute render(view) =~ "session-work"
  end

  test "a session that cannot be created says why", %{conn: conn} do
    # The select only offers templates that exist; a stale choice still
    # has to fail cleanly.
    Control.put_template!("gone", "true\n")
    {:ok, view, _html} = live(conn, "/")
    Ash.destroy!(Control.get_template!("gone"))
    render_submit(view, "create", %{"name" => "doomed-too", "template" => "gone"})
    assert render_async(view) =~ "no template named gone"
    assert {:error, _none} = Control.get_session("doomed-too")
  end

  test "a session's page shows its network activity as it happens", %{conn: conn} do
    session("watched")
    Activity.record("watched", :connection, :mitm, "tls api.example.com (203.0.113.7:443)")
    Activity.record("watched", :dns, :deny, "lookup of tracker.example.com")
    # Recording is asynchronous; reading it back waits for it.
    _synced = :sys.get_state(Activity)

    {:ok, view, html} = live(conn, "/sessions/watched")
    assert html =~ "tls api.example.com"
    assert html =~ "lookup of tracker.example.com"

    Activity.record("watched", :request, 200, "GET https://api.example.com/v1/models")
    _synced = :sys.get_state(Activity)
    assert render(view) =~ "GET https://api.example.com/v1/models"

    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/sessions/ghost")
    Activity.forget("watched")
  end

  test "the terminal page waits for the browser before starting anything", %{conn: conn} do
    session("idle")
    {:ok, view, html} = live(conn, "/sessions/idle/terminal")
    assert html =~ ~s(phx-hook="Terminal")
    refute has_element?(view, "#terminal-starting")
    assert Control.get_session!("idle").status == :stopped
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, "/sessions/ghost/terminal")
  end

  test "templates: edited, made the default, reverted, and variables", %{conn: conn} do
    {:ok, view, html} = live(conn, "/templates")
    assert html =~ "permissions.defaultMode"
    assert has_element?(view, "#template-default", "built in")
    refute has_element?(view, "#delete-template")

    view |> form("#template-form", %{script: "echo mine\r\necho two\r\n"}) |> render_submit()
    assert_patch(view, "/templates/default")
    assert {:ok, %{script: "echo mine\necho two\n", source: :stored}} = Templates.fetch("default")
    assert has_element?(view, "#delete-template", "Revert to built in")

    view |> element("#delete-template") |> render_click()
    assert {:ok, %{source: :builtin}} = Templates.fetch("default")

    {:ok, view, _html} = live(conn, "/templates?new=1")
    view |> form("#template-form", %{name: "rust", script: "apk add rust\n"}) |> render_submit()
    assert_patch(view, "/templates/rust")
    view |> element("#make-default") |> render_click()
    assert Settings.get(:template) == "rust"
    assert has_element?(view, "#template-rust", "default")

    assert view |> form("#var-form", %{name: "CLAUDE_MODEL", value: "opus"}) |> render_submit() =~ "var-CLAUDE_MODEL"
    assert view |> form("#var-form", %{name: "GND_SESSION", value: "x"}) |> render_submit() =~ "Could not set"

    :ok = Settings.put("template", "ghost")
    {:ok, _view, html} = live(conn, "/templates")
    assert html =~ "new sessions"
    assert html =~ "default-missing"
  end

  test "policy: defaults, host rules and proxy headers", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/policy")
    assert has_element?(view, "#default-tls-action option[selected]", "intercept")
    refute has_element?(view, "#default-other-action option", "intercept")

    view |> form("#default-other", %{action: "deny"}) |> render_change()
    assert Settings.get(:other) == :deny

    view |> form("#rule-form", %{host: "*.Tracker.example", action: "deny"}) |> render_submit()
    assert has_element?(view, "#rules", "*.tracker.example")
    assert Policy.decide(nil, :tls, "ads.tracker.example", 443) == :deny

    html =
      view
      |> form("#header-form", %{host: "api.example.com", header: "Authorization", value: "Bearer s3cret"})
      |> render_submit()

    assert html =~ "value hidden"
    refute html =~ "s3cret"
    assert {"authorization", "Bearer s3cret"} in Policy.apply_headers([], nil, "api.example.com")

    # A rule's action changes in place.
    view |> form("#rule-action-0", %{host: "*.tracker.example", action: "passthrough"}) |> render_change()
    assert Policy.decide(nil, :tls, "ads.tracker.example", 443) == :passthrough
    assert has_element?(view, "#rule-action-0 option[selected]", "pass through")

    view |> element("#rules button") |> render_click()
    assert Control.list_rules!() == []

    # The Claude Code token is a header the proxy adds, so it is set here.
    refute has_element?(view, "#agent-header-api\\.anthropic\\.com-authorization")
    html = view |> form("#claude-token-form", %{token: "sk-ant-oat-secret"}) |> render_submit()
    refute html =~ "sk-ant-oat-secret"
    assert html =~ "set; type to replace"
    assert Settings.get(:claude_oauth_token) == "sk-ant-oat-secret"
    assert has_element?(view, "#headers", "from the Claude Code token")
    assert {"authorization", "Bearer sk-ant-oat-secret"} in Policy.apply_headers([], nil, "api.anthropic.com")
    view |> element("#clear-token") |> render_click()
    assert Settings.get(:claude_oauth_token) == nil

    # And so is traffic capture.
    view |> form("#capture-form", %{on: "true"}) |> render_change()
    assert Settings.get(:capture_traffic)
    assert view |> form("#limit-capture_body_kb", %{value: "lots"}) |> render_submit() =~ "positive whole number"
    view |> form("#limit-capture_memory_mb", %{value: "64"}) |> render_submit()
    assert Settings.get(:capture_memory_mb) == 64
    view |> form("#limit-capture_memory_mb", %{value: ""}) |> render_submit()
    assert Settings.get(:capture_memory_mb) == 256
    assert has_element?(view, "#policy-ca-download")
  end

  test "traffic: captured exchanges listed as they happen, opened, filtered and cleared", %{conn: conn} do
    Capture.clear()
    on_exit(fn -> Capture.clear() end)
    {:ok, view, html} = live(conn, "/traffic")
    assert html =~ "Turn capture on"

    view |> form("#capture-toggle", %{on: "true"}) |> render_change()
    assert Capture.enabled?()
    assert render(view) =~ "Capture is on"

    headers = [{"authorization", "Bearer real-secret"}, {"content-type", "application/json"}]
    id = Capture.begin("watched", "POST", "https://api.example.com/v1/messages", headers, ["authorization"])
    _synced = :sys.get_state(Capture)
    assert has_element?(view, "#exchange-#{id}", "https://api.example.com/v1/messages")

    Capture.finish(id, %{
      status: 200,
      request_body: ~s({"model":"x","stream":true}),
      request_size: 27,
      response_headers: [{"content-type", "text/event-stream"}],
      response_body: "event: message_start\ndata: {}\n\n",
      response_size: 31
    })

    other = Capture.begin("other", "GET", "https://elsewhere.example/", [], [])
    Capture.finish(other, %{status: 404, response_body: <<0, 159, 146, 150>>, response_size: 4})
    _synced = :sys.get_state(Capture)
    assert has_element?(view, "#exchange-#{id}", "200")

    # Picking one opens it beside the list.
    view |> element("#exchange-#{id}") |> render_click()
    assert_patch(view, "/traffic?id=#{id}")
    assert has_element?(view, "#request", "added by groundfall")
    assert has_element?(view, "#request", "\"model\": \"x\"")
    assert has_element?(view, "#response", "event: message_start")
    refute render(view) =~ "real-secret"

    view |> element("#exchange-#{other}") |> render_click()
    assert has_element?(view, "#response", "binary")

    assert conn |> get("/traffic/#{id}/request") |> response(200) == ~s({"model":"x","stream":true})
    assert conn |> get("/traffic/0/request") |> response(404)

    # One session's, then all of them.
    session("watched")
    {:ok, view, _html} = live(conn, "/traffic?session=watched")
    assert has_element?(view, "#exchange-#{id}")
    refute has_element?(view, "#exchange-#{other}")

    view |> element("#clear-traffic") |> render_click()
    assert Capture.list("watched") == []
    assert [%{session: "other"}] = Capture.list()
    assert render(view) =~ "Capture is on"
  end

  test "settings, MCP servers and downloads", %{conn: conn} do
    {:ok, view, html} = live(conn, "/settings")
    assert html =~ "memory_mb"
    refute html =~ "setting-tls"

    assert view |> form("#setting-disk_gb", %{value: "plenty"}) |> render_submit() =~ "expected a positive whole number"
    view |> form("#setting-disk_gb", %{value: "80"}) |> render_submit()
    assert Settings.get(:disk_gb) == 80
    view |> form("#setting-disk_gb", %{value: ""}) |> render_submit()
    assert Settings.get(:disk_gb) == 40

    # The proxy's own settings are on the Policy page.
    refute has_element?(view, "#setting-claude_oauth_token")
    refute has_element?(view, "#setting-capture_traffic")

    view
    |> form("#mcp-form", %{name: "docs", transport: "http", target: "https://mcp.example.com/mcp"})
    |> render_submit()

    view |> form("#mcp-form", %{name: "files", transport: "stdio", target: "npx -y server /root"}) |> render_submit()
    assert has_element?(view, "#mcp-docs", "https://mcp.example.com/mcp")
    assert %{command: "npx", args: ["-y", "server", "/root"]} = Control.get_mcp_server!("files")

    assert conn |> get("/ca.pem") |> response(200) =~ "BEGIN CERTIFICATE"
    assert conn |> get("/gnd") |> response(200) =~ "#!/bin/sh"
  end

  defp api(conn, method, path, attributes \\ nil) do
    body = if attributes, do: Jason.encode!(%{data: %{attributes: attributes}})

    conn
    |> put_req_header("accept", "application/vnd.api+json")
    |> put_req_header("content-type", "application/vnd.api+json")
    |> dispatch(@endpoint, method, "/api/json" <> path, body)
  end

  test "JSON:API: sessions, their lifecycle routes and activity", %{conn: conn} do
    session("api-a")

    assert %{"data" => [%{"id" => "api-a", "attributes" => %{"status" => "stopped", "template" => "default"}}]} =
             conn |> api(:get, "/sessions") |> json_response(200)

    assert %{"data" => %{"id" => "api-a"}} = conn |> api(:get, "/sessions/api-a") |> json_response(200)

    # Refused before anything is created: the template does not exist.
    assert %{"errors" => [%{"detail" => detail}]} =
             conn |> api(:post, "/sessions/launch", %{name: "api-b", template: "ghost"}) |> json_response(400)

    assert detail =~ "no template named ghost"
    assert {:error, _none} = Control.get_session("api-b")

    assert %{"errors" => [_invalid]} =
             conn |> api(:post, "/sessions/launch", %{name: "Not Valid"}) |> json_response(400)

    # Stopping what is stopped is fine, and it stays listed.
    assert %{"name" => "api-a", "status" => "stopped"} =
             conn |> api(:post, "/sessions/api-a/stop") |> json_response(201)

    assert %{"errors" => [_none]} = conn |> api(:post, "/sessions/ghost/stop") |> json_response(400)

    Activity.record("api-a", :connection, :deny, "tls blocked.example (203.0.113.9:443)")
    _synced = :sys.get_state(Activity)

    assert [%{"kind" => "connection", "outcome" => "deny", "summary" => "tls blocked.example" <> _rest}] =
             conn |> api(:get, "/sessions/api-a/activity") |> json_response(200)

    assert conn |> api(:post, "/sessions/api-a/remove") |> response(201)
    assert {:error, _gone} = Control.get_session("api-a")
    assert Activity.recent("api-a") == []
  end

  test "JSON:API: policy and templates, without giving secrets back", %{conn: conn} do
    assert conn |> api(:post, "/rules", %{host: "*.tracker.example", action: "deny"}) |> json_response(201)
    assert Policy.decide(nil, :tls, "a.tracker.example", 443) == :deny
    assert %{"data" => [%{"id" => "*.tracker.example"}]} = conn |> api(:get, "/rules") |> json_response(200)
    assert conn |> api(:delete, "/rules/" <> URI.encode("*.tracker.example", &URI.char_unreserved?/1)) |> response(200)
    assert Control.list_rules!() == []

    assert conn
           |> api(:post, "/header_rules", %{host: "api.example.com", header: "authorization", value: "Bearer s3cret"})
           |> json_response(201)

    assert {"authorization", "Bearer s3cret"} in Policy.apply_headers([], nil, "api.example.com")
    listing = conn |> api(:get, "/header_rules?fields[header_rule]=host,header") |> response(200)
    refute listing =~ "s3cret"
    refute conn |> api(:get, "/header_rules") |> response(200) =~ "s3cret"
    assert conn |> api(:get, "/header_rules?fields[header_rule]=value") |> response(400)

    assert conn |> api(:post, "/templates", %{name: "rust", script: "apk add rust\n"}) |> json_response(201)
    available = conn |> api(:get, "/templates/available") |> json_response(200)
    assert %{"source" => "builtin", "default" => true} = Enum.find(available, &(&1["name"] == "default"))
    assert %{"source" => "stored", "script" => "apk add rust\n"} = Enum.find(available, &(&1["name"] == "rust"))

    assert %{"paths" => paths} =
             conn |> get("/api/json/open_api") |> response(200) |> Jason.decode!()

    assert Map.has_key?(paths, "/api/json/sessions/launch")
  end

  defp mcp(conn, method, params) do
    conn
    |> put_req_header("accept", "application/json, text/event-stream")
    |> put_req_header("content-type", "application/json")
    |> post("/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params}))
    |> json_response(200)
  end

  test "MCP: the control plane as tools", %{conn: conn} do
    session("mcp-a")
    assert %{"result" => %{"tools" => tools}} = mcp(conn, "tools/list", %{})
    names = Enum.map(tools, & &1["name"])

    for tool <- ~w(list_sessions launch_session start_session stop_session remove_session session_activity
                   list_templates put_template put_rule) do
      assert tool in names
    end

    # Tools that act on one record say that naming it is required.
    assert "name" in Enum.find(tools, &(&1["name"] == "delete_template"))["inputSchema"]["required"]
    assert "host" in Enum.find(tools, &(&1["name"] == "delete_rule"))["inputSchema"]["required"]

    assert %{"result" => %{"content" => [%{"text" => text}]}} =
             mcp(conn, "tools/call", %{name: "list_sessions", arguments: %{}})

    assert text =~ "mcp-a"

    assert %{"result" => %{"content" => [%{"text" => text}]}} =
             mcp(conn, "tools/call", %{
               name: "put_rule",
               arguments: %{input: %{host: "blocked.example", action: "deny"}}
             })

    assert text =~ "blocked.example"
    assert Policy.decide(nil, :tls, "blocked.example", 443) == :deny
  end
end
