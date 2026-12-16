defmodule Groundfall.Sessions.Server do
  @moduledoc """
  The host side of one running session.

  Booting a session means: make its disk (a thin qcow2 layer over the
  image), its SSH keys and its seed, listen on the socket that will be
  the guest's network, start the VM, open the loopback port that leads
  to the guest's sshd, wait for sshd to answer, and on a session's
  first boot run its template in the guest. From then on this
  process only watches for the VM going away.

  If the VM is already running when this process starts, which is the
  case after a service restart, everything on the guest's side is left
  alone and only the host's half is rebuilt.
  """

  use GenServer, restart: :transient

  alias Groundfall.Agent
  alias Groundfall.Control
  alias Groundfall.Image
  alias Groundfall.Paths
  alias Groundfall.Seed
  alias Groundfall.Sessions
  alias Groundfall.Templates
  alias Groundfall.Vmm
  alias Horizon.Net
  alias Horizon.Net.Dns
  alias Horizon.Net.Forward
  alias Horizon.Net.Link
  alias Horizon.Proxy.Router

  require Logger

  @registry Groundfall.Sessions.Registry
  @ssh_wait 90_000
  @check_interval 2_000

  @spec start_link(String.t()) :: GenServer.on_start()
  def start_link(name), do: GenServer.start_link(__MODULE__, name, name: {:via, Registry, {@registry, name}})

  @doc "Waits for the session to be ready and returns its attach script."
  @spec await(GenServer.server(), timeout()) :: {:ok, Path.t()} | {:error, String.t()}
  def await(server, timeout) do
    with {:error, _message} = failed <- GenServer.call(server, :await, timeout) do
      # A failed server lingers a moment to answer whoever else waits.
      # Returning only once it is gone keeps a prompt retry from being
      # answered by it with the same, now stale, failure.
      ref = Process.monitor(server)

      receive do
        {:DOWN, ^ref, :process, _pid, _reason} -> failed
      after
        2_000 -> failed
      end
    end
  catch
    :exit, {:timeout, _call} -> {:error, "timed out waiting for the VM to boot"}
    :exit, _gone -> {:error, "the session stopped while booting; see its console.log"}
  end

  @doc "Shuts the VM down and ends this process."
  @spec stop(GenServer.server()) :: :ok
  def stop(server) do
    GenServer.call(server, :stop, 60_000)
  catch
    :exit, _gone -> :ok
  end

  @impl true
  def init(name), do: {:ok, %{name: name, dir: Paths.session(name), attach: nil}, {:continue, :boot}}

  @impl true
  def handle_continue(:boot, state) do
    Control.update_session!(Control.get_session!(state.name), %{status: :starting})

    case boot(state) do
      {:ok, state} ->
        Control.update_session!(Control.get_session!(state.name), %{status: :running})
        Process.send_after(self(), :check, @check_interval)
        {:noreply, state}

      {:error, message} ->
        Logger.error("#{state.name}: #{message}")
        Vmm.impl().stop(state.dir, 0)
        {:noreply, %{state | attach: {:error, message}}, {:continue, :fail}}
    end
  end

  # Whoever is waiting in `await/2` is answered from the mailbox before
  # the process goes away.
  def handle_continue(:fail, state) do
    Process.send_after(self(), :give_up, 100)
    {:noreply, state}
  end

  @impl true
  def handle_call(:await, _from, %{attach: {:error, message}} = state), do: {:reply, {:error, message}, state}
  def handle_call(:await, _from, state), do: {:reply, {:ok, state.attach}, state}

  def handle_call(:stop, _from, state) do
    Vmm.impl().stop(state.dir, 15_000)
    Dns.forget(state.name)
    {:stop, :normal, :ok, state}
  end

  @impl true
  def handle_info(:check, state) do
    if Vmm.impl().running?(state.dir) do
      Process.send_after(self(), :check, @check_interval)
      {:noreply, state}
    else
      Logger.info("#{state.name}: VM exited")
      mark_stopped(state.name)
      {:stop, :normal, state}
    end
  end

  def handle_info(:give_up, state) do
    mark_stopped(state.name)
    {:stop, :normal, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp mark_stopped(name) do
    with {:ok, session} <- Control.get_session(name), do: Control.update_session(session, %{status: :stopped})
  end

  defp boot(state) do
    session = Control.get_session!(state.name)
    dir = state.dir
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    adopting? = Vmm.impl().running?(dir)

    with {:ok, agent} <- Agent.fetch(session.agent),
         {:ok, image} <- Image.load(session.image),
         :ok <- ensure_keys(dir, session.name),
         :ok <- if(adopting?, do: :ok, else: prepare(dir, session, agent, image)),
         {:ok, link} <- start_link_to_guest(dir, session),
         :ok <- if(adopting?, do: :ok, else: start_vm(dir, session, image)),
         {:ok, forward} <- Forward.start_link(link: link, guest_port: 22),
         port = Forward.port(forward),
         :ok <- await_ssh(dir, port, System.monotonic_time(:millisecond) + @ssh_wait),
         attach = write_attach_script(dir, session.name, port),
         :ok <- detach_stale_terminals(adopting?, attach),
         :ok <- apply_template(dir, session, attach) do
      Logger.info("#{session.name}: ready, ssh on 127.0.0.1:#{port}")
      {:ok, %{state | attach: attach}}
    end
  end

  defp prepare(dir, session, agent, image) do
    with :ok <- ensure_disk(dir, session, image) do
      material = %{
        authorized_key: File.read!(Path.join(dir, "id_ed25519.pub")),
        host_key: File.read!(Path.join(dir, "host_key")),
        host_public_key: File.read!(Path.join(dir, "host_key.pub"))
      }

      Seed.write(Path.join(dir, "seed.tar"), session, agent, material)
    end
  end

  defp ensure_disk(dir, session, image) do
    disk = Path.join(dir, "disk.qcow2")

    if File.exists?(disk) do
      :ok
    else
      args = ["create", "-q", "-f", "qcow2", "-b", image.rootfs, "-F", image.rootfs_format, disk, "#{session.disk_gb}G"]
      run("qemu-img", args)
    end
  end

  # Two key pairs: the one the host logs in with, and the guest's host
  # key, generated here so the host can verify the guest from the first
  # connection instead of trusting whatever answers.
  defp ensure_keys(dir, name) do
    with :ok <- ensure_key(Path.join(dir, "id_ed25519"), "gnd-#{name}"),
         :ok <- ensure_key(Path.join(dir, "host_key"), "root@#{name}") do
      [type, key | _comment] = dir |> Path.join("host_key.pub") |> File.read!() |> String.split()
      File.write!(Path.join(dir, "known_hosts"), "gnd-#{name} #{type} #{key}\n")
    end
  end

  defp ensure_key(path, comment) do
    if File.exists?(path),
      do: :ok,
      else: run("ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", comment, "-f", path])
  end

  defp run(command, args) do
    case System.cmd(command, args, stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, _status} -> {:error, "#{command} failed: #{String.trim(output)}"}
    end
  rescue
    ErlangError -> {:error, "#{command} is not installed"}
  end

  defp start_link_to_guest(dir, session) do
    Link.start_link(
      socket_path: Path.join(dir, "net.sock"),
      session: session.name,
      guest_ip: Net.guest_ip(),
      gateway_ip: Net.gateway_ip(),
      guest_mac: session.mac |> String.split(":") |> Enum.map(&String.to_integer(&1, 16)) |> :binary.list_to_bin(),
      router: &Router.route/1,
      # Decide on the SYN where the host settles it, so the guest sees
      # real latency and real refusals.
      preroute: &Router.preroute/1,
      mtu: Net.mtu(),
      # With GROUNDFALL_PCAP set in the service's environment, every frame
      # is also written to net.pcap in the session's directory.
      pcap: if(System.get_env("GROUNDFALL_PCAP"), do: Path.join(dir, "net.pcap"))
    )
  end

  defp start_vm(dir, session, image) do
    {cpus, memory_mb} = Sessions.resources(session)

    Vmm.impl().start(%{
      name: session.name,
      dir: dir,
      image: image,
      disk: Path.join(dir, "disk.qcow2"),
      seed: Path.join(dir, "seed.tar"),
      net_socket: Path.join(dir, "net.sock"),
      mac: session.mac,
      cpus: cpus,
      memory_mb: memory_mb
    })
  end

  defp await_ssh(dir, port, deadline) do
    cond do
      ssh_answers?(port) ->
        :ok

      not Vmm.impl().running?(dir) ->
        {:error, "the VM exited while booting; see #{Path.join(dir, "console.log")}"}

      System.monotonic_time(:millisecond) > deadline ->
        {:error, "sshd in the guest did not answer; see #{Path.join(dir, "console.log")}"}

      true ->
        Process.sleep(250)
        await_ssh(dir, port, deadline)
    end
  end

  defp ssh_answers?(port) do
    case :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 1_000) do
      {:ok, socket} ->
        result = :gen_tcp.recv(socket, 4, 1_500)
        :gen_tcp.close(socket)
        result == {:ok, "SSH-"}

      {:error, _reason} ->
        false
    end
  end

  # Runs the session's template in the guest unless it already has been
  # (the guest keeps a marker on its disk). What it printed is kept in
  # the session directory either way.
  defp apply_template(_dir, %{template: nil}, _attach), do: :ok

  defp apply_template(dir, session, attach) do
    log = Path.join(dir, "template.log")

    {output, status} = in_guest(attach, Templates.apply_command())

    if output != "", do: File.write!(log, output)

    if status == 0 do
      :ok
    else
      tail = output |> String.split("\n", trim: true) |> Enum.take(-8) |> Enum.join("\n")

      {:error,
       "template #{session.template} failed with status #{status}; the session was stopped and the template runs again when it next starts. Output is in #{log}:\n#{tail}"}
    end
  end

  defp detach_stale_terminals(false, _attach), do: :ok

  defp detach_stale_terminals(true, attach) do
    in_guest(attach, Groundfall.Terminal.cleanup_command())
    :ok
  end

  defp in_guest(attach, command),
    do: System.cmd("sh", ["-c", ~s(exec "$0" "$1" < /dev/null), attach, command], stderr_to_stdout: true)

  # `gnd` execs this script. With no arguments it attaches to the
  # session's tmux, starting the agent in it if it is not there; with
  # arguments it runs them in the guest instead.
  defp write_attach_script(dir, name, port) do
    path = Path.join(dir, "attach")

    File.write!(path, """
    #!/bin/sh
    # Written by groundfall each time the session starts.
    : "${TERM:=xterm-256color}"
    export TERM
    if [ "$#" -eq 0 ]; then
      set -- "tmux -u new-session -A -s #{name} #{Seed.agent_script_path()}"
    fi
    tty=-T
    [ -t 0 ] && tty=-t
    [ -n "${GND_TTY:-}" ] && tty=-tt
    # The guest may have no terminfo for the local terminal (Ghostty's
    # xterm-ghostty, say), and tmux will not start without it. It falls
    # back to the name without xterm- (ncurses has ghostty and kitty),
    # then to xterm-256color.
    if [ "$tty" != -T ]; then
      set -- 'for t in "$TERM" "${TERM#xterm-}" xterm-256color; do
        for d in ~/.terminfo /etc/terminfo /usr/share/terminfo /lib/terminfo; do
          [ -f "$d/${t%"${t#?}"}/$t" ] && break 2
        done
      done
      TERM=$t; export TERM;' "$@"
    fi
    exec ssh $tty -p #{port} -i '#{dir}/id_ed25519' \\
      -o IdentitiesOnly=yes -o IdentityAgent=none -o UserKnownHostsFile='#{dir}/known_hosts' \\
      -o HostKeyAlias=gnd-#{name} -o HostKeyAlgorithms=ssh-ed25519 \\
      -o StrictHostKeyChecking=yes -o LogLevel=ERROR \\
      root@127.0.0.1 "$@"
    """)

    File.chmod!(path, 0o700)
    path
  end
end
