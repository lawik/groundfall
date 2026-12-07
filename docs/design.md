# Design notes

Why groundfall is built the way it is, and what was looked at along the
way. Claims marked *unverified* come from documentation or inference and
were not tested here; everything in "measured" was, on one Linux x86_64
host with KVM and QEMU 8.2, unless it names macOS, where it was an
Apple M2 with HVF and QEMU 10.0.

## The shape

One service per machine. It owns:

* a **control plane**, Ash resources in SQLite: sessions, settings,
  rules, header rules, MCP servers;
* a **data plane**: per VM, a userspace network stack that is the guest's
  only link, a router that applies policy per connection, and an
  intercepting HTTP proxy;
* the **VMs**, through a small VMM abstraction.

The data plane never reads the database. `Groundfall.Policy` and
`Groundfall.Settings` hold compiled copies in memory that a notifier
rebuilds after every change, so a rule change applies to the next
connection and a policy decision costs no I/O.

## Networking: own the cable

The requirement is that all guest traffic can be terminated and proxied
by us. The usual ways to get there each give something up:

| Approach | Problem |
| --- | --- |
| Proxy environment variables in the guest | Not transparent; anything that ignores them goes around |
| tap device + nftables TPROXY/REDIRECT | Needs root and host network changes; Linux only |
| An existing userspace stack (slirp, passt, gvproxy) | They NAT to the real destination; none hands every flow to another process with its original address |
| Redirect inside the guest to a tunnel | Needs a guest agent; the guest is the thing not trusted |

So the service is the network. QEMU's `-netdev stream` connects the
guest's virtio-net device to a unix socket and sends each Ethernet frame
with a 4-byte length in front. `Groundfall.Net.Link` accepts that
socket, and from there on it is ARP (answer for every address), IPv4,
TCP (`Groundfall.Net.Conn`, one process per connection), DNS and ICMP
echo. No privileges, no host configuration, and the same mechanism on
macOS.

The link cannot lose, reorder or corrupt frames, which is what makes a
TCP implementation in a few hundred lines honest: there is flow control
in both directions and a retransmit timer as a backstop, and no
congestion control, SACK or reassembly.

### The seam

A `Conn` terminates the guest's TCP and bridges it to an ordinary socket
on the host. Which socket is the router's decision:

* passthrough: the address the guest dialled;
* mitm: one of two loopback listeners, TLS or plain, both serving the
  same proxy plug. The stack registers the source port of its connection
  in `Groundfall.Proxy.Flows` first, which is how the proxy knows which
  guest connection a request belongs to, and why it refuses anything
  else that connects.

Everything above TCP therefore only ever sees host sockets. That is the
line along which the data plane can be replaced: a faster TCP
terminator, in whatever language, only has to deliver host sockets to
the same router.

### On eBPF

eBPF needs packets in the host kernel, which this design avoids on
purpose: that would mean a tap device, privileges, and no macOS. If the
stack becomes a bottleneck the nearer step is a vhost-user device or a
small Rust process with smoltcp, speaking the same socket protocol.
eBPF with TPROXY remains an option for Linux servers where privileges
are not a concern. It should wait until the feature set has settled,
since policy that lives in Elixir today would have to be expressible as
maps the kernel side reads.

### Measured

* Cold start of a new session to a shell over SSH: 4.6 s.
* `gnd run` on a running session: 0.2 to 0.3 s.
* 200 MB through SSH: 2.8 s guest to host, 2.2 s host to guest.
* 13.5 MB HTTPS download through the intercepting proxy: 29 MB/s (not
  known whether the proxy or the remote end was the limit).

## Choosing a VMM

What groundfall needs: direct kernel boot, two block devices, a serial
console, a control channel, memory that is returned when freed, and the
one that decides it: **the guest's NIC as raw frames on a socket,
without root**.

| VMM | Linux | macOS | Frames on a socket without root | Memory return | Notes |
| --- | --- | --- | --- | --- | --- |
| Firecracker | yes | **no** | no, tap only | balloon with free page reporting, virtio-mem | No virtiofs. Tap means CAP_NET_ADMIN or a pre-made tap |
| Cloud Hypervisor | yes | no | only as vhost-user (shared-memory virtqueues) | balloon with reporting, virtio-mem | Would need the stack to speak vhost-user |
| **QEMU** | yes (KVM) | yes (HVF) | **yes**, `-netdev stream` / `dgram` | balloon with reporting on Linux; not on HVF (measured, below) | Heaviest, most mature. `microvm` machine is x86 only |
| libkrun / krunkit | yes | yes | yes, unix stream (same framing as QEMU) or datagram | reporting only; a macOS mode that really frees pages is in the unreleased 2.0 API | A library: we would write the launcher. 1.x to 2.0 API break under way |
| Virtualization.framework (vfkit) | no | yes | yes, one frame per datagram | classic balloon only; freed pages stay with the guest | macOS only |
| crosvm | yes | no | vhost-user | *unverified* | |

(From a survey of each project's documentation and source in December
2026. Firecracker not running on macOS and being tap-only, and QEMU's
socket netdevs, are from primary sources; boot-time figures elsewhere
were not re-measured and are left out.)

Firecracker is out on both counts that matter: no macOS, and no way to
get frames without a tap device. **QEMU is the one VMM that meets the
requirements on both platforms today**, so it is the first backend, with
the `q35` machine on x86 and `virt` on ARM.

`Groundfall.Vmm` is a behaviour so that this is not permanent. libkrun
is the candidate to watch: it speaks the same stream framing, boots
faster, and its 2.0 API has the only documented way to actually return
guest memory on macOS. A second backend should not need changes outside
its own module.

Also worth knowing about: microsandbox pairs libkrun with smoltcp
in-process, which is the closest existing thing to this design.

## CPU and memory: give each VM the machine

The approach is to not divide the machine up. Every VM gets all the
host's cores and a memory ceiling of half its RAM, and the host sorts it
out:

* **CPU** overcommits naturally. vCPUs are host threads; an idle guest
  uses none.
* **Memory** is a ceiling, not a reservation. Guest RAM is anonymous
  memory that the host only backs once the guest touches a page. The
  virtio balloon's free page reporting then tells the host about pages
  the guest has freed, and QEMU gives them back.

Measured on KVM: a 15.7 GB guest sat at about 1.2 GB resident, went to
4.1 GB after writing 3 GB to tmpfs, and was back at 1.2 GB eight seconds
after deleting it.

What this does not handle:

* **Page cache.** A guest that reads a lot of disk fills its RAM with
  cache, which is not free memory and is not reported. Over time a busy
  VM drifts towards its ceiling. The fix is on the roadmap: a governor
  that watches host memory and inflates balloons or drops caches in idle
  guests.
* **Everyone at once.** The ceilings add up to more than the host has.
  If several guests really use their share at the same time, the host
  swaps or its OOM killer picks a QEMU. Lower `memory_mb` if that is a
  realistic load.
* **macOS.** QEMU's balloon discards pages with `madvise`, and libkrun's
  header notes that on macOS this does not release memory a guest has
  written. A VM there holds its high-water mark until it is restarted.
  Measured on macOS: writing 3 GB to tmpfs in a guest took the QEMU
  process's physical footprint (what Activity Monitor reports) from
  4.4 GB to 7.3 GB, and it was still 7.3 GB 20 seconds after the file
  was deleted. Its resident size did fall, which looks like memory
  coming back but is not: the footprint also counts memory macOS has
  compressed or swapped. This is the main reason to look at libkrun 2.0
  for that platform.

## The guest

### The seed contract

Per-session configuration reaches the guest as a tar archive on a
second, read-only virtio disk. The image's whole obligation is:

    tar -xf /dev/vdb -C /run/groundfall && sh /run/groundfall/setup.sh

on each boot, before sshd. The script is generated on the host. This
replaces cloud-init, which would bring Python and a slower boot for
features that are not needed, and it needs no ISO or filesystem tooling
on the host: Erlang writes the tar.

### Which distribution

The requirements pull in two directions: minimal, but able to install
whatever an agent decides it needs.

**Alpine** (the default). About 590 MB with the kernel, modules and
Claude Code; a new session is usable in under five seconds; `apk add` is fast
and works through the proxy. The cost is musl. Software distributed as
prebuilt glibc binaries does not run: some Python wheels without
musllinux builds, Playwright's browsers, various vendor CLIs. Claude
Code itself supports Alpine and runs.

**Debian or Ubuntu minimal.** glibc, so nearly everything prebuilt just
works, and `apt` is what agents know best. Larger, and boots slower with
systemd. This is the practical second image, and the one to reach for
when Alpine's musl gets in the way.

**Others considered**: Void (glibc, small, runit, but a less familiar
package manager for agents); Wolfi (glibc with apk, but built for
containers and ships no kernel).

### Nix

Two different things could be meant, and they come out differently.

*NixOS as the guest* is very good at the "start a VM with a very
specific setup" half. An image is a pure function of a configuration, so
it is reproducible and cacheable, and projects like microvm.nix already
build kernel, initrd and a compressed store for exactly these VMMs, and
can share the host's `/nix/store` into guests so that an "image" is
almost nothing. It would implement the seed contract as a small systemd
unit.

It is a poor fit for the other half. Changing things as you go means
either `nix shell`/`nix profile`, which works but evaluates nixpkgs
(slow, and hungry for memory) and is something agents are much less
fluent in than `apt`, or it means running software that was not built
for NixOS, which fails by default: prebuilt dynamically linked binaries
expect a loader and libraries at paths NixOS does not have. `nix-ld`
softens that and does not remove it. For agents that constantly
download toolchains, language runtimes and vendor binaries, that
friction is the main cost.

*Nix as the image builder* for a conventional guest is possible but
buys little over the shell script that builds the Alpine image now.

Suggested position: Alpine by default, Debian as the compatibility
image, and NixOS as an opt-in third for sessions that should start from
a pinned, declared environment, with `nix-ld` enabled. Because images
are defined by the seed contract, all three can coexist and a session
simply names its image.

## Agents

`Groundfall.Agent` is a behaviour with four callbacks: files to place in
the guest, environment variables, the script that starts or resumes the
agent, and headers the proxy should add on its behalf. Nothing else
knows about Claude Code.

### What Claude Code lets a host inject

Checked against the Claude Code documentation in December 2026.

**MCP servers**

* `--mcp-config <file or JSON>` adds servers for one run; with
  `--strict-mcp-config` they are the only ones. **Used here**, without
  strict, so users can still add servers inside a VM.
* `/etc/claude-code/managed-mcp.json` is exclusive: with it present
  users cannot add servers at all, and interactive `--mcp-config` fails
  at startup. Right for a locked-down mode, wrong as the default.
* Managed settings can also allow or deny servers by URL pattern or
  exact command (`allowedMcpServers`, `deniedMcpServers`).
* Transports: stdio, http, sse (deprecated), and ws in config files.
* A remote server that answers 401 starts an OAuth flow that needs a
  browser. A fixed `Authorization` header avoids it, and here that
  header can be a proxy header rule instead of being in the guest.

**Settings**, in order of precedence: managed
(`/etc/claude-code/managed-settings.json` and a `managed-settings.d/`),
`--settings`, project, user. The managed files are the natural target
for anything a session must not be able to turn off: permission rules,
hooks, and environment. Not used yet.

**Hooks** can be HTTP endpoints. A `PreToolUse` HTTP hook that returns a
permission decision would let the groundfall service approve or deny
tool calls from outside the VM. By default a hook that fails or times
out does not block, so a policy hook must set `onFailure: "block"`.

**Instructions**: `/etc/claude-code/CLAUDE.md` is loaded for every
session and cannot be excluded by the user; `--append-system-prompt` is
the per-run equivalent.

**Network**: the native binary trusts the system certificate store, so
installing the CA in the guest is enough, and `NODE_EXTRA_CA_CERTS`
covers Node tools it starts. Observed here: Claude Code in a guest
reached `api.anthropic.com` through the intercepting proxy without any
proxy-specific setting. Whether it pins certificates anywhere is not
documented; nothing observed suggests it.

**Credentials**: `ANTHROPIC_AUTH_TOKEN` and `CLAUDE_CODE_OAUTH_TOKEN`
are sent as `Authorization: Bearer`, `ANTHROPIC_API_KEY` as `X-Api-Key`.
The documentation describes gateways that hold the real credential, and
replacing the header at the proxy is the same idea. Whether the client
checks the shape of a token before using it is *unverified*, as is the
whole path against the real API. A `setup-token` token does not permit
Remote Control, and Remote Control is disabled when `ANTHROPIC_BASE_URL`
points elsewhere, which is one reason interception here is transparent
instead of using that variable.

**First run**: the trust dialog is skipped by setting
`projects[<dir>].hasTrustDialogAccepted` in `~/.claude.json`. The start
script also sets `hasCompletedOnboarding`, which is not documented but
worked with Claude Code 2.1.336: a fresh VM goes straight to the prompt.

### The Agent SDK

For headless runs the SDK offers more than the CLI flags do:

* `mcpServers` with **in-process servers** (`createSdkMcpServer`), tools
  that run in the host program and skip all allow and deny checks;
* `canUseTool`, a callback for every permission prompt;
* `hooks` as callbacks;
* `spawnClaudeCodeProcess` (TypeScript), a custom spawner meant for
  running the CLI somewhere else, such as inside a VM, while the SDK
  program stays outside.

That last one is the natural bridge: an SDK process on the host, the
Claude Code process in the guest over SSH, with tools and permission
decisions answered on the host. It is on the roadmap, not built.

## The web UI

One service, two front ends. `gnd` and the web UI are both thin: every
action is an Ash action in `Groundfall.Control` or a function in
`Groundfall.Sessions`, and the UI is Phoenix LiveView over those, kept
current by `Groundfall.Events` (an Ash notifier announces each change)
instead of polling the database.

The terminal is skyfall's: xterm.js in the page, and on the server a
port running the session's attach script, the same script `gnd` execs,
with a terminal forced on the far end. Nothing about a session is
specific to how it was opened, so a browser and a shell can be attached
to the same tmux at once.

The network view comes from the data plane. The router, the proxy and
the DNS relay each record a line in `Groundfall.Activity` when they
decide something; it keeps the last few hundred per session in memory.
It is there to look over an agent's shoulder, not to be an audit log.

Traffic capture goes one step further, and only when it is switched on:
the proxy tees each body into its own process as it streams past, up to
a limit, and hands the whole exchange to `Groundfall.Proxy.Capture`
when the response ends. That keeps the relay itself unchanged, costs
nothing with capture off, and leaves the data plane's hot path free of
anything slower than appending to a buffer. Kept exchanges live in ETS
under a memory budget, oldest dropped first; lists carry only
summaries, so a page of them never copies bodies. Values the policy
injects never enter the capture: the stored request headers are
redacted before they are kept, and bodies are masked of those values in
case a server echoes them.

The same actions are served to programs: JSON:API through
`ash_json_api` and an MCP endpoint through `ash_ai`, both on the web
listener. Starting, stopping and removing a session are generic
actions, not updates and destroys, because they take as long as the VM
does while the session's own process writes to its record; an update
would hold a write to SQLite open around all of that.

There is no login, deliberately not half of one. The listener's address
is the access control (loopback by default), and a check of the `Host`
header and the WebSocket origin keeps DNS rebinding from turning any
web page into a client. See `GroundfallWeb.Access`.

## Things decided against, for now

* **A host tmux per VM**, as in nightsky. QEMU is daemonized with its
  console on a socket and in a log file, which leaves one less
  dependency and nothing to keep in step.
* **Host-side tmux for the agent.** The agent's tmux is inside the
  guest, so it survives the service restarting; a host-side one would
  die with the SSH connection that the service carries.
