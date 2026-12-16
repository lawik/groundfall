# Roadmap

Roughly in the order they seem worth doing.

## Soon

* **Memory on macOS.** QEMU on HVF does not give back what a guest
  frees, so a VM there holds its high-water mark (docs/design.md).
  libkrun 2.0 documents a way to return it.
* **Published images**, so starting needs no image build.
* **A glibc image** (Debian) beside Alpine, built to the same seed
  contract, for software that ships glibc-only binaries.
* **Packaging**: a release, systemd user unit and launchd plist, and
  `gnd` installed with it.
* **Verify the Claude token path** against the real API, and work out
  Remote Control through the proxy (it likely needs WebSocket support).
* **Share a host directory** into a session (virtiofs on Linux, 9p or
  virtiofs on macOS), read-only or read-write per session.

## Data plane

* **WebSocket and upgrade support** in the intercepting proxy.
* **Relay early responses** (a 413 before the upload has finished)
  instead of answering 502.
* **Flow log** in SQLite and `gnd flows <name>`: what each session
  connected to, what was denied.
* **Captured traffic on disk and as HAR**, so a capture outlives a
  restart and opens in a browser's network tools; and capture turned on
  per session, not only for all of them.
* **Per-session policy**, on top of the global rules.
* **Request and response hooks**: a behaviour for interceptors, so that
  rewriting or blocking by method, path or body is a module and not a
  patch to the proxy.
* **Services at the gateway address**: MCP servers and other endpoints
  hosted by groundfall itself, reachable from the guest at `10.0.2.2`
  without existing on any real network.
* **Drop the static network setup from the seed script**: the link
  answers DHCP now (and NTP), so images that expect DHCP already work.
* **Larger MTU** on the link, to cut per-packet work, and a NIF for
  checksums if profiling says so.
* **Pin the resolved address** when connecting upstream, closing the
  resolve-then-connect gap in the private-network check.
* **Move the TCP termination out of the BEAM** if it becomes the
  bottleneck. The seam is already there: whatever terminates TCP only
  has to hand the router a host socket. Candidates are a vhost-user
  device with smoltcp, or on Linux a tap device with TPROXY and eBPF,
  which needs privileges this design otherwise avoids. Policy stays in
  Elixir either way.

## VMs

* **Offload idle disks to S3-compatible storage** and restore them on
  demand. Session disks are self-contained qcow2 layers over an
  immutable image, so an offloaded session is one compressed object plus
  its row in the database.
* **Hibernate idle sessions** to disk instead of leaving them resident,
  and resume on `gnd <name>`.
* **Memory pressure governor**: watch host memory and inflate balloons
  or drop guest page caches in idle sessions before the host swaps.
* **Image layers**: bake a session's disk into a new image, so a
  prepared toolchain is the starting point for the next sessions.
* **A second VMM** behind `Groundfall.Vmm`: libkrun for both platforms,
  or Cloud Hypervisor on Linux.
* **A NixOS image** for sessions that should start from an exact,
  pinned setup.

## Agents and control

* **More agents** behind `Groundfall.Agent`.
* **A login for the web UI and API**, so they can listen somewhere less
  private than loopback or a tailnet.
* **More in the web UI**: per-session rules, and holding a request for
  approval.
* **Templates with files**, not only a script, and re-applying a
  changed template to an existing session.
* **Driving agents through the Claude Agent SDK** for headless runs.
