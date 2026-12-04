defmodule Groundfall.Vmm do
  @moduledoc """
  What groundfall needs from a virtual machine monitor.

  The requirements that shape the choice of VMM are all here: boot a
  kernel directly, attach two block devices, and above all connect the
  guest's network device to a unix socket instead of anything on the
  host's network (see `Groundfall.Net.Link`).

  A VM is started detached from this process and found again through its
  directory, so that restarting the service leaves VMs running.

  `Groundfall.Vmm.Qemu` is the only implementation. It is the one VMM
  that meets these requirements on both Linux and macOS today; the
  behaviour exists so that another (libkrun, Cloud Hypervisor) can be
  added per platform.
  """

  @type spec :: %{
          name: String.t(),
          dir: Path.t(),
          image: Groundfall.Image.t(),
          disk: Path.t(),
          seed: Path.t(),
          net_socket: Path.t(),
          mac: String.t(),
          cpus: pos_integer(),
          memory_mb: pos_integer()
        }

  @doc "Starts the VM described by `spec`, detached."
  @callback start(spec()) :: :ok | {:error, String.t()}

  @doc "Whether the VM whose state is in `dir` is running."
  @callback running?(dir :: Path.t()) :: boolean()

  @doc "Asks the guest to power off, and stops the VM regardless after `timeout` ms."
  @callback stop(dir :: Path.t(), timeout()) :: :ok

  @doc "Host memory the VM currently holds, in bytes, if it runs and that can be told."
  @callback memory_bytes(dir :: Path.t()) :: non_neg_integer() | nil

  @doc "The command that attaches a terminal to the VM's serial console."
  @callback console_command(dir :: Path.t()) :: String.t()

  @doc "The configured VMM."
  @spec impl() :: module()
  def impl(), do: Application.get_env(:groundfall, :vmm, Groundfall.Vmm.Qemu)
end
