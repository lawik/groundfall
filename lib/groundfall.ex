defmodule Groundfall do
  @moduledoc """
  Agent sessions in small VMs of their own, with every byte of their
  network traffic passing through this application.

  The pieces, from the outside in:

    * `Groundfall.Api` and `Groundfall.Cli` - the control socket and the
      `gnd` command line served over it.
    * `Groundfall.Control` - the control plane: sessions, settings and
      policy as Ash resources in SQLite.
    * `Groundfall.Sessions` - booting, adopting and stopping the VM
      behind each session, through a `Groundfall.Vmm`.
    * `Groundfall.Seed` and `Groundfall.Agent` - what gets put into a
      guest, and what is specific to the agent running there.
    * `Groundfall.Net.Link` - the data plane's entry: a userspace
      network stack that is the guest's only way out.
    * `Groundfall.Proxy` - where intercepted connections are opened up,
      checked against `Groundfall.Policy` and sent on.
  """
end
