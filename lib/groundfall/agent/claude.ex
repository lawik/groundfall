defmodule Groundfall.Agent.Claude do
  @moduledoc """
  Claude Code, run interactively inside the guest's tmux session.

  MCP servers reach it through `--mcp-config`, pointing at a file this
  module writes into the guest from the `Groundfall.Control.McpServer`
  records. That leaves the user free to add servers of their own inside
  the VM; putting the same file at `/etc/claude-code/managed-mcp.json`
  instead would make the list exclusive.

  Credentials can stay on the host: with the `claude_oauth_token`
  setting set, the guest is given a placeholder token and the proxy
  replaces the `Authorization` header on requests to the API.
  """

  @behaviour Groundfall.Agent

  alias Groundfall.Settings

  @mcp_config "/etc/groundfall/mcp.json"
  @placeholder "groundfall-token-is-added-by-the-proxy"
  @api_host "api.anthropic.com"

  @impl true
  def id(), do: "claude"

  @impl true
  def files(context) do
    servers = Map.new(context.mcp_servers, &{&1.name, mcp_entry(&1)})
    [{@mcp_config, Jason.encode_to_iodata!(%{"mcpServers" => servers}, pretty: true), 0o644}]
  end

  defp mcp_entry(%{transport: :stdio} = server),
    do: %{"command" => server.command, "args" => server.args, "env" => server.env}

  defp mcp_entry(server),
    do: %{"type" => Atom.to_string(server.transport), "url" => server.url, "headers" => server.headers}

  @impl true
  def env(context) do
    # The native binary reads the system trust store, where the CA also
    # is; this covers the Node-based tools it starts.
    base = [{"NODE_EXTRA_CA_CERTS", context.ca_path}]
    if Settings.get(:claude_oauth_token), do: [{"CLAUDE_CODE_OAUTH_TOKEN", @placeholder} | base], else: base
  end

  @impl true
  def header_rules() do
    case Settings.get(:claude_oauth_token) do
      nil -> []
      token -> [{@api_host, "authorization", "Bearer #{token}"}]
    end
  end

  @impl true
  def script(context) do
    history = "$HOME/.claude/projects/" <> String.replace(context.workspace, "/", "-")
    remote_control = if Settings.get(:claude_remote_control), do: " --remote-control", else: ""
    mcp = if context.mcp_servers == [], do: "", else: " --mcp-config #{@mcp_config}"

    # The trust dialog and first-run screens would otherwise sit waiting
    # for input in a session nobody may be attached to. Their keys in
    # ~/.claude.json are not documented, so this is best effort.
    """
    #!/bin/sh
    cd #{context.workspace} || exit 1
    [ -f "$HOME/.claude.json" ] || echo '{}' > "$HOME/.claude.json"
    jq --arg dir #{context.workspace} \\
      '.projects[$dir].hasTrustDialogAccepted = true | .resumeReturnDismissed = true | .hasCompletedOnboarding = true' \\
      "$HOME/.claude.json" > "$HOME/.claude.json.tmp" && mv "$HOME/.claude.json.tmp" "$HOME/.claude.json"

    # A conversation recorded under this name is resumed, newest first.
    session_id=$(ls -t #{history}/*.jsonl 2>/dev/null | while read -r file; do
      grep -q '"agentName":"#{context.session}"' "$file" && basename "$file" .jsonl && break
    done)

    set -- --name #{context.session}#{remote_control}#{mcp}
    [ -n "$session_id" ] && set -- --resume "$session_id" "$@"
    exec claude "$@"
    """
  end
end
