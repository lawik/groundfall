defmodule Groundfall.Vmm.Qemu do
  @moduledoc """
  Runs guests under QEMU, accelerated by KVM on Linux and by
  Hypervisor.framework on macOS.

  The guest's network device is a `-netdev stream` connected to the
  session's unix socket, which carries raw Ethernet frames and needs no
  privileges, tap device or helper process. QEMU keeps trying to
  reconnect to it, so the VM carries on, with its connections reset,
  when the groundfall service restarts.

  Memory is given as a ceiling, not a reservation: guest RAM is only
  backed by host memory once the guest touches it, and the balloon's
  free page reporting hands pages the guest frees back to the host. On
  KVM that is what lets every VM be offered a large share of the machine
  at once. On macOS the pages a guest has used are not known to come
  back, so a VM there should be expected to hold its high-water mark.
  """

  @behaviour Groundfall.Vmm

  alias Groundfall.Vmm.Qmp

  @impl true
  def start(spec) do
    with {:ok, binary} <- binary(),
         {:ok, reconnect} <- reconnect_option(binary) do
      args = args(spec, reconnect)

      case System.cmd(binary, args, stderr_to_stdout: true) do
        {_output, 0} -> :ok
        {output, _status} -> {:error, "qemu failed to start: #{String.trim(output)}"}
      end
    end
  end

  defp args(spec, reconnect) do
    image = spec.image

    [
      ["-name", "gnd-#{spec.name}"],
      machine(),
      ["-smp", "#{spec.cpus}", "-m", "#{spec.memory_mb}M"],
      ["-kernel", image.kernel, "-append", image.cmdline],
      if(image.initrd, do: ["-initrd", image.initrd], else: []),
      ["-drive", "file=#{spec.disk},if=virtio,format=qcow2,discard=unmap,detect-zeroes=unmap"],
      ["-drive", "file=#{spec.seed},if=virtio,format=raw,readonly=on"],
      ["-netdev", "stream,id=net0,server=off,addr.type=unix,addr.path=#{spec.net_socket},#{reconnect}"],
      ["-device", "virtio-net-pci,netdev=net0,mac=#{spec.mac}"],
      ["-device", "virtio-balloon-pci,free-page-reporting=on,deflate-on-oom=on"],
      ["-device", "virtio-rng-pci"],
      ["-qmp", "unix:#{qmp_socket(spec.dir)},server=on,wait=off"],
      [
        "-chardev",
        "socket,id=console,path=#{console_socket(spec.dir)},server=on,wait=off,logfile=#{console_log(spec.dir)}"
      ],
      ["-serial", "chardev:console"],
      ["-display", "none", "-daemonize", "-pidfile", pid_file(spec.dir)]
    ]
    |> List.flatten()
  end

  defp machine() do
    accel =
      case :os.type() do
        {:unix, :darwin} -> "hvf"
        _linux -> "kvm"
      end

    case arch() do
      "aarch64" -> ["-machine", "virt,gic-version=max", "-accel", accel, "-cpu", "host"]
      _x86_64 -> ["-machine", "q35", "-accel", accel, "-cpu", "host"]
    end
  end

  defp arch() do
    case to_string(:erlang.system_info(:system_architecture)) do
      "aarch64" <> _rest -> "aarch64"
      "arm64" <> _rest -> "aarch64"
      _other -> "x86_64"
    end
  end

  defp binary() do
    name = "qemu-system-#{arch()}"

    case System.find_executable(name) do
      nil -> {:error, "#{name} is not installed"}
      path -> {:ok, path}
    end
  end

  # The option was renamed, with its unit, in QEMU 9.2.
  defp reconnect_option(binary) do
    with {output, 0} <- System.cmd(binary, ["--version"]),
         [_all, major, minor] <- Regex.run(~r/version (\d+)\.(\d+)/, output) do
      if {String.to_integer(major), String.to_integer(minor)} >= {9, 2},
        do: {:ok, "reconnect-ms=1000"},
        else: {:ok, "reconnect=1"}
    else
      _unreadable -> {:error, "could not read the QEMU version"}
    end
  end

  @impl true
  def running?(dir) do
    case os_pid(dir) do
      nil -> false
      pid -> match?({_output, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))
    end
  end

  @impl true
  def memory_bytes(dir) do
    with pid when is_binary(pid) <- os_pid(dir),
         {output, 0} <- System.cmd("ps", ["-o", "rss=", "-p", pid], stderr_to_stdout: true),
         {kilobytes, _rest} <- Integer.parse(String.trim(output)) do
      kilobytes * 1024
    else
      _unknown -> nil
    end
  end

  defp os_pid(dir) do
    with {:ok, contents} <- File.read(pid_file(dir)),
         pid = String.trim(contents),
         true <- pid =~ ~r/\A\d+\z/ do
      pid
    else
      _none -> nil
    end
  end

  @impl true
  def stop(dir, timeout) do
    Qmp.execute(qmp_socket(dir), "system_powerdown")
    await_exit(dir, timeout) or force_stop(dir)
    :ok
  end

  defp force_stop(dir) do
    Qmp.execute(qmp_socket(dir), "quit")
    pid = os_pid(dir)
    if not await_exit(dir, 3_000) and pid != nil, do: System.cmd("kill", ["-9", pid], stderr_to_stdout: true)
  end

  defp await_exit(dir, remaining) when remaining <= 0, do: not running?(dir)

  defp await_exit(dir, remaining) do
    if running?(dir) do
      Process.sleep(200)
      await_exit(dir, remaining - 200)
    else
      true
    end
  end

  @impl true
  def console_command(dir), do: "socat -,raw,echo=0,escape=0x1d UNIX-CONNECT:#{console_socket(dir)}"

  @doc "The file the guest's serial console is logged to."
  @spec console_log(Path.t()) :: Path.t()
  def console_log(dir), do: Path.join(dir, "console.log")

  defp console_socket(dir), do: Path.join(dir, "console.sock")
  defp qmp_socket(dir), do: Path.join(dir, "qmp.sock")
  defp pid_file(dir), do: Path.join(dir, "qemu.pid")
end
