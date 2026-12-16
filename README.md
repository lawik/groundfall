# Groundfall

Coding-agent sessions in small VMs of their own, on your own machine, with
every byte of their network traffic passing through a proxy you control.

```sh
gnd                # start a session with a generated name and attach to it
gnd my-session     # attach to my-session, creating it if it does not exist
gnd list           # sessions, most recently used first
```

A session is a lightweight VM, a tmux session inside it, and an agent
(Claude Code, for now) inside that. Sessions never share a VM. Detach
with `Ctrl-b d` and the agent keeps working; `gnd my-session` again picks
it back up, and after the VM has been stopped, resumes the conversation.

The same service has a web UI, at <http://localhost:4455> by default:
sessions and what they take, a terminal on each, what each guest is
doing on the network as it happens, and the templates, policy and
settings.

Groundfall is the local sibling of [nightsky](https://github.com/lawik/nightsky)
and [skyfall](https://github.com/lawik/skyfall): one service per machine
(laptop, desktop), no fleet, no tailnet.

**Status: early.** It works end to end on Linux x86_64 with KVM and on
macOS on Apple Silicon with HVF, which are the only places it has been
run. See [Limitations](#limitations).

## What makes it different

The guest has one network interface, and the other end of it is not a
network. It is a unix socket held by the groundfall service, which
implements Ethernet, ARP, IP, TCP and DNS in userspace. There is no tap
device, no bridge, no NAT rule and no root needed on the host. Nothing
leaves a VM unless code in this application sends it.

That makes interception transparent. Nothing in the guest is configured
to use a proxy. A connection to `api.example.com:443` is accepted by the
service *as* `api.example.com`, classified by its first bytes (the TLS
server name or HTTP `Host` header), and then, depending on policy:

* **mitm** (default for TLS and HTTP): TLS is terminated with a
  certificate signed by a CA that exists only on your machine and that
  guests are made to trust. The request can be read, changed, and is then
  replayed to the real host over a properly verified connection.
* **passthrough** (default for everything else, such as SSH): connected
  straight to where the guest was going, logged with the hostname it
  resolved, but not opened.
* **deny**: reset, and the name does not resolve.

```
gnd ──unix socket──▶ groundfall service ──────────────────────────────▶ internet
 │                    │  control plane: Ash + SQLite                ▲
 │                    │    sessions, settings, rules, MCP servers   │
 │                    │  data plane:                                │
 └──ssh (loopback)──▶ │    userspace TCP/IP ─▶ router ─▶ MITM proxy ┘
                      │         ▲
                      │         │ Ethernet frames over a unix socket
                      └──QEMU───┴──▶ VM: Alpine, sshd, tmux, agent
```

What this is for:

* **Credentials that never enter the VM.** A header rule sets
  `Authorization` (or any header) on requests to a host, at the proxy.
  The guest holds a placeholder.
* **Seeing and limiting what an agent talks to.** Every connection is
  logged with its hostname; rules decide per host pattern.
* **Injecting things into sessions.** MCP servers are configured once on
  the host and appear in every session.

## Getting started

Requirements on the host: Elixir 1.20+, `qemu-system-*` and `qemu-img`,
`ssh` and `ssh-keygen`, `curl`, and `socat` for `gnd console`. KVM on
Linux (`/dev/kvm` readable and writable by your user). On macOS,
`brew install qemu socat` covers it; HVF needs nothing set up.

```sh
mix setup                                   # dependencies, and the web UI's assets

# Build the guest image. On macOS, or on Linux without root, in a VM:
priv/images/alpine/build-in-vm.sh ~/.local/share/groundfall/images/alpine
# ... or on Linux as root (apk's install scripts chroot):
sudo priv/images/alpine/build.sh ~/.local/share/groundfall/images/alpine

mix run --no-halt                           # the service
ln -s "$PWD/priv/gnd" ~/.local/bin/gnd      # the CLI
gnd                                         # or open http://localhost:4455
```

`build-in-vm.sh` boots a throwaway Alpine VM from Alpine's netboot
files and runs `build.sh` in it, which takes a minute or two. Either
way the image is for the host's own architecture.

In development (`MIX_ENV=dev`) the data directory is `tmp/groundfall` in
the project, so build the image into `tmp/groundfall/images/alpine` and
point the CLI at it with `export GROUNDFALL_HOME=$PWD/tmp/groundfall`.

The first `gnd` of a session takes about five seconds: create the disk,
boot, wait for sshd. Claude Code will ask you to `/login` unless you set
up a token (below).

## The `gnd` command

```
gnd [name] [--template <t>]    attach to a session, creating it if needed
gnd run <name> <command...>    run a command in a session's VM
gnd list                       sessions, most recently used first
gnd stop <name>                shut a session's VM down, keeping its disk
gnd rm <name>                  delete a session and its disk
gnd console <name>             the VM's serial console (Ctrl-] leaves)
gnd config [set <key> <value> | unset <key>]
gnd rule [set <host> mitm|passthrough|deny | rm <host>]
gnd header [set <host> <header> <value> | rm <host> <header>]
gnd template [show <name> | set <name> <file> | rm <name> | default <name>]
gnd template var [set <NAME> <value> | rm <NAME>]
gnd mcp [add <name> --url <url> [--sse] | add <name> -- <command...> | rm <name>]
gnd ca                         path of the CA certificate guests trust
gnd completion bash|zsh
```

`gnd` is a POSIX shell script that forwards its arguments to the service
over a unix socket and prints the answer; to attach, it then replaces
itself with an `ssh` into the VM. All the logic is in the service
(`Groundfall.Cli`).

## The web UI

The service serves a web UI on `http://127.0.0.1:4455`. It is the same
control plane as `gnd`, so the two can be mixed freely.

* **Sessions**: every session with its state, the host memory its VM
  holds against its ceiling, and the size of its disk; create (with a
  template), start, stop, remove.
* **A session's page**: the network activity of its guest as it happens
  (each connection and what was decided for it, each relayed request and
  its status, each refused lookup), its template's output and its serial
  console.
* **Terminal**: the session's tmux in the browser. It is the same tmux
  session `gnd <name>` attaches to, so both can be open at once, and
  opening it starts a stopped session.
* **Traffic**: whole requests and responses of intercepted connections,
  with headers and bodies, while traffic capture is on (below).
* **Policy**: everything the proxy is told: the defaults, host rules,
  the headers it adds (the Claude Code token among them), traffic
  capture and its limits, and the CA certificate guests trust.
* **Templates** and **Settings**: everything `gnd template`, `gnd mcp`
  and the rest of `gnd config` do.

**The UI has no login.** Whoever can reach its port can open a root
shell in every session, read what guests do and change the policy, so
where it listens is the access control:

```sh
gnd config set web_bind 100.64.0.7        # e.g. this machine's tailnet address
gnd config set web_hosts desk.example.ts.net
gnd config set web_port 4455
gnd config set web false                  # no web UI at all
```

These apply when the service next starts. On the default, loopback,
any user of the machine can open it, which the `gnd` socket does not
allow; turn it off on a shared machine. Requests are only answered when
they name this machine (`localhost`, one of its addresses, its host
name, or a name in `web_hosts`), which keeps a web page from reaching
the UI through a DNS name of its own that points at 127.0.0.1.

To check in from another device, either bind it to an address on a
private network such as a tailnet, or leave it on loopback and forward
the port: `ssh -L 4455:localhost:4455 desk`.

## The API and MCP endpoint

The web listener also serves the control plane to programs, with the
same access rule as the pages: whoever can reach the port may use it.

* **MCP** at `http://localhost:4455/mcp` (streamable HTTP), so an agent
  can run sessions: `list_sessions`, `launch_session`, `start_session`,
  `stop_session`, `remove_session`, `session_activity`,
  `list_templates`, `put_template`, `delete_template`, `list_rules`,
  `put_rule`, `delete_rule`.

  ```sh
  claude mcp add --transport http groundfall http://localhost:4455/mcp
  ```

* **JSON:API** under `/api/json`, described by OpenAPI at
  `/api/json/open_api` with a browsable copy at `/api/json/swaggerui`.

  ```sh
  api=http://localhost:4455/api/json
  json='content-type: application/vnd.api+json'
  curl -H "$json" -d '{"data":{"attributes":{"name":"work","template":"default"}}}' $api/sessions/launch
  curl $api/sessions
  curl "$api/sessions/work/activity?limit=20"
  curl -X POST -H "$json" $api/sessions/work/stop      # also /start and /remove
  curl -H "$json" -d '{"data":{"attributes":{"host":"*.example.com","action":"deny"}}}' $api/rules
  ```

  `launch` and `start` answer when the VM is ready. Rules, proxy
  headers, MCP servers, templates and template variables are plain
  resources (`/rules`, `/header_rules`, `/mcp_servers`, `/templates`,
  `/template_vars`); a proxy header's value can be written but is never
  given back.

Guests cannot reach any of it: connections from a VM to the web
listener are refused by the data plane whatever the policy says, even
with `allow_private_networks` on.

### Policy

```sh
gnd rule set '*.internal.example.com' deny
gnd rule set github.com passthrough       # e.g. for a client that pins certificates
gnd config set other deny                 # refuse all TCP that is not TLS or HTTP
gnd rule                                  # show rules and defaults
```

`*` matches any run of characters; the longest matching pattern wins.
Rules take effect on the next connection. Connections that are passed
through are refused if they lead to a private, loopback or link-local
address, and so are intercepted requests whose host resolves to one,
unless `allow_private_networks` is set.

### Credentials at the proxy

```sh
gnd header set api.example.com authorization 'Bearer real-secret'
```

Requests to that host through the intercepting proxy get the header set,
replacing whatever the guest sent. For Claude Code specifically:

```sh
gnd config set claude_oauth_token "$(claude setup-token)"   # see caveat below
```

puts a placeholder token in the guest's environment and the real one on
requests to `api.anthropic.com`. **This path is implemented and unit
tested but has not been tried against the real API.** A token from
`setup-token` also does not allow Remote Control.

Secrets are stored in plain text in the SQLite database, in a directory
only your user can read.

### Traffic capture

```sh
gnd config set capture_traffic true       # or the switch on the Traffic page
gnd config set capture_body_kb 4096       # per body; default 1024
gnd config set capture_memory_mb 512      # all of it; default 256
```

With capture on, the proxy keeps each request it relays from then on,
whole: method, URL, headers and body as they went upstream, and the
status, headers and body that came back. The Traffic page lists them as
they happen, for every session or one, and shows a streamed response as
pending until it ends. Bodies are decompressed (gzip, deflate, zstd)
and JSON is pretty-printed for reading; the download link gives a body
as it was sent.

Captured traffic is kept in memory only and is gone when the service
restarts. Each body is cut off at `capture_body_kb`, and past
`capture_memory_mb` the oldest exchanges are dropped. Values of headers
the proxy adds are never kept, and are masked if a server echoes them
back; everything else is kept as sent, including any credential a guest
sends itself. Only intercepted traffic can be captured: a connection
that is passed through is never decrypted.

### Templates

A template is a shell script that sets a new session's VM up. It runs
once, as root in the guest, the first time the VM is up, so it has the
network (through the proxy) and can install what the session needs. The
session opens when the script has succeeded.

```sh
gnd template                       # what there is, and which is the default
gnd template show default          # a starting point for your own
gnd template set rust ./rust.sh    # store one ("-" reads standard input)
gnd my-session --template rust     # a new session from it
gnd template default rust          # ... or every new session from it
gnd template var set CLAUDE_MODEL opus
```

Every new session is set up from a template: the one named by the
`template` setting unless `--template` names another, and if that
template does not exist the session is not created. Out of the box the
setting points at the built-in `default`, which puts Claude Code in auto
permission mode, sets the model from `CLAUDE_MODEL` when that variable
is set, turns auto memory off and refuses agent-to-agent messages.
Storing a template named `default` replaces the built-in one;
`gnd template rm default` brings it back.

The script starts in the workspace with `GND_SESSION`, `GND_WORKSPACE`,
`GND_AGENT` and `GND_TEMPLATE` in its environment, along with the
template variables. Variables end up inside the guest, so keep secrets
out of them and in header rules.

If the script fails, the session is stopped and `gnd` prints the end of
its output (all of it is in `<data dir>/s/<name>/template.log`). It runs
again from the top the next time the session starts, so write it to
survive that. A run is cut off after 14 minutes. Changing a template
affects sessions created afterwards, never ones already set up.

### MCP servers

```sh
gnd mcp add docs --url https://mcp.example.com/mcp
gnd mcp add files -- npx -y @modelcontextprotocol/server-filesystem /root/workspace
```

Servers are written into the guest at boot and handed to Claude Code
with `--mcp-config`, so sessions get them when they next start. A stdio
server's command runs inside the VM. An HTTP server is reached from
inside the VM, which means through the proxy, so its credentials can be
a header rule instead of being in the guest's config.

### Settings

`gnd config` lists them. The ones that matter most:

| Setting | Default | |
| --- | --- | --- |
| `cpus` | every host core | vCPUs per VM |
| `memory_mb` | half the host's RAM | memory *ceiling* per VM |
| `disk_gb` | 40 | size a session's disk can grow to |
| `template` | default | template new sessions are set up from |
| `tls`, `http`, `other` | mitm, mitm, passthrough | what to do when no rule matches |

CPU and memory are deliberately generous. vCPUs are threads that cost
nothing while idle, and guest memory is only backed by host memory once
touched and is handed back when freed (measured on KVM: a guest that
filled and freed 3 GB went from 1.2 GB resident to 4.1 GB and back to
1.2 GB within seconds). See [docs/design.md](docs/design.md) for what
this does not cover.

**On macOS memory is not handed back.** A VM holds on to the most it
has used until it stops (measured, see the design notes). On a Mac that
will run several busy sessions, lower the ceiling:
`gnd config set memory_mb 8192`.

## How a session is put together

* **Disk**: a thin qcow2 layer over the image's root filesystem, in
  `<data dir>/s/<name>/`. Only what the session writes takes space.
* **Seed**: a tar archive attached as a second read-only disk, rebuilt at
  every boot. The image unpacks it and runs its `setup.sh`, which
  configures the network, installs the SSH keys and the CA, and writes
  the agent's files. A guest image is anything that honours that
  contract (`Groundfall.Seed`); it need not be Alpine.
* **Template**: on the first boot, once sshd answers, the session's
  template script is run in the guest over SSH. A marker on the
  session's disk keeps it from running again.
* **SSH**: the host generates both the login key and the guest's host
  key, so the first connection is verified, not trusted. The way in is a
  loopback port that the userspace stack connects to the guest's sshd.
* **VM lifetime**: QEMU is started detached. Restarting the service
  resets the VM's connections and nothing else; the agent in tmux keeps
  running and the service re-adopts the VM.

The data directory is `$GROUNDFALL_HOME`, else
`$XDG_DATA_HOME/groundfall`, else `~/.local/share/groundfall`.

## Running it as a service

Not packaged yet. Build a release where it can stay:

```sh
mix setup                                       # if not done: the web UI's assets
MIX_ENV=prod mix release --path ~/.local/lib/groundfall
```

It uses the default data directory, `~/.local/share/groundfall`, which
is where `gnd` looks too.

**macOS**: a launchd agent, started at login and restarted if it exits.

```sh
cat > ~/Library/LaunchAgents/groundfall.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>groundfall</string>
  <key>ProgramArguments</key>
  <array>
    <string>$HOME/.local/lib/groundfall/bin/groundfall</string>
    <string>start</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>LANG</key>
    <string>en_US.UTF-8</string>
    <key>RELEASE_DISTRIBUTION</key>
    <string>none</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>AbandonProcessGroup</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$HOME/Library/Logs/groundfall.log</string>
  <key>StandardErrorPath</key>
  <string>$HOME/Library/Logs/groundfall.log</string>
</dict>
</plist>
EOF
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/groundfall.plist
```

* `PATH` has to reach QEMU; launchd's default does not include
  Homebrew's `/opt/homebrew/bin`.
* `ProcessType` `Interactive` keeps macOS from throttling the service
  and the VMs it starts as background work.
* `AbandonProcessGroup` keeps launchd from stopping VMs along with the
  service. They carry on and are adopted when it next starts.
* `RELEASE_DISTRIBUTION` `none` leaves out Erlang distribution, which
  would otherwise listen on every interface.

After rebuilding the release, restart it with
`launchctl kickstart -k gui/$(id -u)/groundfall`. To stop it,
`launchctl bootout gui/$(id -u)/groundfall`; it comes back at the next
login unless the plist is removed.

**Linux**: a systemd user unit should work but is untested. If you
write the unit, set `KillMode=process`: QEMU stays in the unit's
cgroup, and the default would stop every VM whenever the service
restarts.

## Debugging

* `<data dir>/s/<name>/console.log` is the guest's serial console;
  `/var/log/groundfall-seed.log` in the guest is the seed script's output.
* A session's page in the web UI shows its recent connections and
  requests; the service's log has the same lines for every session.
  For what was in those requests, turn on traffic capture.
  Under the launchd agent above, that log is
  `~/Library/Logs/groundfall.log`.
* Start the service with `GROUNDFALL_PCAP=1` and every frame to and from
  each guest is written to `net.pcap` in its session directory.

## Limitations

* Run on Linux x86_64 with KVM and on macOS 26 on an Apple M2 with HVF
  so far. The arguments for Intel Macs and for Linux on ARM are written
  but untested.
* On macOS a VM does not give back memory its guest has freed until it
  stops.
* The network stack does IPv4 TCP, DNS over UDP, and ping. Everything
  else is dropped: other UDP (so no QUIC, by design, and no NTP), IPv6,
  IP fragments.
* The intercepting proxy speaks HTTP/1.1 and HTTP/2 to the guest and
  HTTP/1.1 upstream. It does not handle WebSocket upgrades, gRPC
  trailers, or a response that arrives before the request body has been
  sent (the guest gets a 502). Responses are re-chunked, so
  `Content-Length` is lost. Set hosts that need these to `passthrough`.
* A client that pins certificates fails under `mitm`.
* The private-address check on intercepted requests resolves the name
  separately from the connection that follows, so a resolver that
  changes its answer in between defeats it.
* It is all Elixir, including the TCP stack. Measured here: 70 to 90 MB/s
  through SSH in either direction. That is plenty for agents and not for
  much else.

## Development

```sh
mix precommit    # compile with warnings as errors, format, credo --strict, test
```

The network stack and the proxy are the
[horizon](https://github.com/lawik/horizon) library, shared with
nightsky; Groundfall supplies its policy and settings through
`Groundfall.NetHooks`. Horizon's own tests need no VM: its link test
plays the guest, speaking raw Ethernet frames to the stack.

More:

* [docs/design.md](docs/design.md): the decisions and what was looked at
  to make them (VMMs, guest OS, Nix, memory, the Claude integration).
* [ROADMAP.md](ROADMAP.md)

## License

Apache-2.0, see [LICENSE.md](LICENSE.md).
