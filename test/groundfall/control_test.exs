defmodule Groundfall.ControlTest do
  @moduledoc """
  The control plane through the `gnd` command line, and the policy and
  settings the data plane reads from it.
  """
  use ExUnit.Case, async: false

  alias Groundfall.Agent
  alias Groundfall.Cli
  alias Groundfall.Control
  alias Groundfall.Names
  alias Groundfall.Policy
  alias Groundfall.Seed
  alias Groundfall.Sessions
  alias Groundfall.Settings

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
    :ok
  end

  defp gnd(args) do
    case Cli.run(args) do
      {:ok, output} -> IO.iodata_to_binary(output)
      other -> other
    end
  end

  test "defaults: TLS and HTTP are intercepted, the rest passes" do
    assert Policy.decide("s", :tls, "example.com", 443) == :mitm
    # SSH falls under the setting for other TCP connections.
    assert Policy.decide("s", :ssh, "example.com", 22) == :passthrough
    assert Policy.decide("s", :http, "example.com", 80) == :mitm
    assert Policy.decide("s", :unknown, "example.com", 22) == :passthrough
    assert Policy.decide("s", :unknown, nil, 22) == :passthrough
    assert Policy.decide("s", :dns, "example.com", 53) == :allow
  end

  test "rules: the most specific pattern wins and takes effect at once" do
    assert gnd(["rule", "set", "*.example.com", "deny"]) =~ "deny"
    assert gnd(["rule", "set", "api.example.com", "passthrough"]) =~ "passthrough"

    assert Policy.decide("s", :tls, "www.example.com", 443) == :deny
    assert Policy.decide("s", :dns, "www.example.com", 53) == :deny
    assert Policy.decide("s", :tls, "api.example.com", 443) == :passthrough
    assert Policy.decide("s", :dns, "api.example.com", 53) == :allow
    assert Policy.decide("s", :tls, "example.com", 443) == :mitm
    assert gnd(["rule"]) =~ ~r/\*\.example\.com\s+deny/

    assert gnd(["rule", "rm", "*.example.com"]) =~ "removed"
    assert Policy.decide("s", :tls, "www.example.com", 443) == :mitm
    assert {:error, _usage} = gnd(["rule", "set", "x.com", "maybe"])
  end

  test "settings are typed, checked and listed without revealing secrets" do
    assert Settings.get(:disk_gb) == 40
    assert gnd(["config", "set", "disk_gb", "80"]) =~ "disk_gb set"
    assert Settings.get(:disk_gb) == 80
    assert {:error, "expected a positive whole number"} = gnd(["config", "set", "disk_gb", "lots"])
    assert {:error, "unknown setting nope"} = gnd(["config", "set", "nope", "1"])

    assert gnd(["config", "set", "tls", "passthrough"]) =~ "set"
    assert Policy.decide("s", :tls, "example.com", 443) == :passthrough

    gnd(["config", "set", "claude_oauth_token", "sk-secret"])
    refute gnd(["config"]) =~ "sk-secret"
    assert gnd(["config", "unset", "disk_gb"]) =~ "default"
    assert Settings.get(:disk_gb) == 40
  end

  test "header rules replace what the guest sent, case-insensitively" do
    gnd(["header", "set", "*.example.com", "Authorization", "Bearer real"])
    headers = [{"accept", "*/*"}, {"authorization", "Bearer placeholder"}]

    assert Policy.apply_headers(headers, "s", "api.example.com") |> Enum.sort() ==
             [{"accept", "*/*"}, {"authorization", "Bearer real"}]

    assert Policy.apply_headers(headers, "s", "other.org") == headers
    refute gnd(["header"]) =~ "Bearer real"
  end

  test "the Claude token setting becomes a header rule and a placeholder in the guest" do
    {:ok, agent} = Agent.fetch("claude")
    context = %{session: "s", workspace: "/root/workspace", ca_path: "/ca.crt", mcp_servers: []}
    refute List.keymember?(agent.env(context), "CLAUDE_CODE_OAUTH_TOKEN", 0)

    gnd(["config", "set", "claude_oauth_token", "sk-ant-real"])
    assert [{"authorization", "Bearer sk-ant-real"}] = Policy.apply_headers([], "s", "api.anthropic.com")
    assert {"CLAUDE_CODE_OAUTH_TOKEN", placeholder} = List.keyfind(agent.env(context), "CLAUDE_CODE_OAUTH_TOKEN", 0)
    refute placeholder =~ "sk-ant-real"
  end

  test "MCP servers are stored and rendered into the agent's config" do
    assert gnd(["mcp", "add", "docs", "--url", "https://mcp.example.com/mcp"]) =~ "docs added"
    assert gnd(["mcp", "add", "files", "--", "npx", "-y", "server", "/root"]) =~ "files added"
    assert gnd(["mcp"]) =~ ~r/files\s+stdio\s+npx -y server \/root/

    {:ok, agent} = Agent.fetch("claude")

    context = %{
      session: "work",
      workspace: "/root/workspace",
      ca_path: "/ca.crt",
      mcp_servers: Control.list_mcp_servers!()
    }

    [{"/etc/groundfall/mcp.json", json, _mode}] = agent.files(context)

    assert %{
             "mcpServers" => %{
               "docs" => %{"type" => "http", "url" => "https://mcp.example.com/mcp"},
               "files" => %{"command" => "npx", "args" => ["-y", "server", "/root"]}
             }
           } = Jason.decode!(json)

    assert agent.script(context) =~ "--name work --mcp-config /etc/groundfall/mcp.json"
    assert gnd(["mcp", "rm", "docs"]) =~ "removed"
  end

  test "the seed is a tar archive with a setup script and the agent's files" do
    {:ok, session} = Control.create_session(%{name: "seeded", agent: "claude", image: "alpine", disk_gb: 10})
    {:ok, agent} = Agent.fetch("claude")
    path = Path.join(System.tmp_dir!(), "gnd-seed-#{System.unique_integer([:positive])}.tar")

    material = %{
      authorized_key: "ssh-ed25519 AAAA client",
      host_key: "PRIVATE",
      host_public_key: "ssh-ed25519 BBBB host"
    }

    assert :ok = Seed.write(path, session, agent, material)
    {:ok, entries} = :erl_tar.extract(String.to_charlist(path), [:memory])
    files = Map.new(entries, fn {name, contents} -> {to_string(name), contents} end)

    assert files["setup.sh"] =~ "hostname seeded"
    assert files["setup.sh"] =~ "ip route add default via 10.0.2.2"
    assert files["setup.sh"] =~ "chmod 755 '/etc/groundfall/agent'"
    assert files["ca.crt"] =~ "BEGIN CERTIFICATE"
    assert files["authorized_keys"] == "ssh-ed25519 AAAA client"
    assert files["files/etc/groundfall/agent"] =~ "exec claude"
    assert files["files/etc/profile.d/groundfall.sh"] =~ "NODE_EXTRA_CA_CERTS"
  end

  test "sessions: names are checked, MACs assigned, and they are listed" do
    assert {:error, _invalid} =
             Control.create_session(%{name: "Not Valid", agent: "claude", image: "alpine", disk_gb: 10})

    assert {:error, _reserved} = Control.create_session(%{name: "list", agent: "claude", image: "alpine", disk_gb: 10})
    {:ok, session} = Control.create_session(%{name: "my-session", agent: "claude", image: "alpine", disk_gb: 10})
    assert session.mac =~ ~r/\A52:54:00(:[0-9a-f]{2}){3}\z/
    assert session.status == :stopped

    assert gnd(["list"]) =~ ~r/my-session\s+stopped\s+claude/
    assert gnd(["names"]) == "my-session\n"
    assert {:error, "no session named ghost"} = gnd(["stop", "ghost"])
    assert {:error, "session names are" <> _rest} = gnd(["Bad_Name"])
    assert Names.valid?(Names.generate())
  end

  test "templates: a built-in default, replaced and restored, and variables" do
    assert gnd(["template"]) =~ ~r/default\s+builtin\s+default/
    assert gnd(["template", "show", "default"]) =~ "permissions.defaultMode"
    assert {:error, "default is built in" <> _rest} = gnd(["template", "rm", "default"])

    assert gnd(["template", "set", "default", "echo mine\n"]) =~ "default stored"
    assert gnd(["template"]) =~ ~r/default\s+stored\s+default/
    assert gnd(["template", "show", "default"]) == "echo mine\n"
    assert gnd(["template", "rm", "default"]) =~ "built-in one applies again"
    assert gnd(["template", "show", "default"]) =~ "permissions.defaultMode"

    assert {:error, _invalid} = gnd(["template", "set", "Not Valid", "true"])
    assert {:error, "no template named ghost" <> _rest} = gnd(["template", "default", "ghost"])
    assert gnd(["template", "set", "rust", "apk add rust\n"]) =~ "rust stored"
    assert gnd(["template", "default", "rust"]) =~ "set up from rust"
    assert Settings.get(:template) == "rust"

    assert gnd(["template", "var", "set", "CLAUDE_MODEL", "it's opus"]) =~ "CLAUDE_MODEL set"
    assert gnd(["template", "var"]) =~ ~r/CLAUDE_MODEL\s+it's opus/
    assert {:error, _reserved} = gnd(["template", "var", "set", "GND_SESSION", "x"])
    assert {:error, _invalid} = gnd(["template", "var", "set", "not-a-name", "x"])
    assert gnd(["template", "var", "rm", "CLAUDE_MODEL"]) =~ "removed"
  end

  test "templates: new sessions need theirs to exist, and carry it on the seed" do
    assert gnd(["config", "set", "template", "ghost"]) =~ "template set"
    assert {:error, "no template named ghost" <> _rest} = Sessions.ensure("needs-template")
    assert {:error, _none} = Control.get_session("needs-template")
    assert gnd(["template"]) =~ "new sessions cannot be created"

    Control.put_template!("rust", "apk add rust\n")
    Control.put_template_var!("CLAUDE_MODEL", "it's opus")

    {:ok, session} =
      Control.create_session(%{name: "seeded", agent: "claude", image: "alpine", template: "rust", disk_gb: 10})

    assert {:error, "seeded already exists" <> _rest} = Sessions.ensure("seeded", template: "rust")
    assert gnd(["list"]) =~ ~r/seeded\s+stopped\s+claude\s+rust/

    path = Path.join(System.tmp_dir!(), "gnd-template-seed-#{System.unique_integer([:positive])}.tar")
    on_exit(fn -> File.rm(path) end)
    {:ok, agent} = Agent.fetch("claude")
    material = %{authorized_key: "key", host_key: "host", host_public_key: "host.pub"}
    assert :ok = Seed.write(path, session, agent, material)
    {:ok, entries} = :erl_tar.extract(String.to_charlist(path), [:memory])
    files = Map.new(entries, fn {name, contents} -> {to_string(name), contents} end)

    assert files["template.sh"] == "apk add rust\n"
    assert files["template.env"] =~ "GND_SESSION='seeded'\n"
    assert files["template.env"] =~ "GND_TEMPLATE='rust'\n"
    assert files["template.env"] =~ "CLAUDE_MODEL='it'\\''s opus'\n"
    assert files["apply-template"] =~ "/var/lib/groundfall/template"

    # Once the template is gone there is nothing to apply, and the
    # session still boots.
    Ash.destroy!(Control.get_template!("rust"))
    assert :ok = Seed.write(path, session, agent, material)
    {:ok, entries} = :erl_tar.extract(String.to_charlist(path), [:memory])
    refute Enum.any?(entries, fn {name, _contents} -> to_string(name) == "template.sh" end)
  end
end
