# The default groundfall template: Claude Code set up to work unattended
# in a VM that is its own sandbox.
#
# Replace it with `gnd template set default <file>`, or store another
# template and make it the default with `gnd template default <name>`.
# `gnd template show default` prints this file as a starting point.
#
# Template variables used (`gnd template var set <NAME> <value>`):
#
#   CLAUDE_MODEL   model new sessions start on, e.g. opus; unset leaves
#                  Claude Code's own default
set -eu

settings="$HOME/.claude/settings.json"
mkdir -p "$HOME/.claude"
[ -f "$settings" ] || echo '{}' > "$settings"

# - auto permission mode: the VM is the sandbox, and what leaves it goes
#   through the proxy, so the agent is not stopped to ask.
# - a model, only where none has been chosen.
# - each agent on its own: no memory carried between conversations
#   unless the operator puts it there, and no messages to or from other
#   agents.
# - no nonessential traffic: telemetry, error reporting, auto-updates
#   and feedback prompts stay off, so what crosses the proxy is the
#   agent's own work.
jq --arg model "${CLAUDE_MODEL:-}" '
  .permissions.defaultMode = "auto"
  | (if $model != "" and .model == null then .model = $model else . end)
  | .autoMemoryEnabled = false
  | .crossSessionInbound = "refuse"
  | .permissions.deny = ((.permissions.deny // []) + ["SendMessage", "ListAgents"] | unique)
  | .env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1"
' "$settings" > "$settings.tmp"
mv "$settings.tmp" "$settings"
