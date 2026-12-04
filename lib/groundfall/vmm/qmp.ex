defmodule Groundfall.Vmm.Qmp do
  @moduledoc """
  A minimal client for QEMU's machine protocol: connect, negotiate, run
  one command, disconnect. A QMP socket serves one client at a time, so
  connections are never held.
  """

  @timeout 5_000

  @doc "Runs `command` against the QMP socket at `path`."
  @spec execute(Path.t(), String.t(), map()) :: {:ok, term()} | {:error, term()}
  def execute(path, command, arguments \\ %{}) do
    options = [:binary, active: false, packet: :line, buffer: 1_048_576]

    with {:ok, socket} <- :gen_tcp.connect({:local, path}, 0, options, @timeout) do
      result =
        with {:ok, %{"QMP" => _greeting}} <- read(socket),
             {:ok, _capabilities} <- run(socket, "qmp_capabilities", %{}) do
          run(socket, command, arguments)
        end

      :gen_tcp.close(socket)
      result
    end
  end

  defp run(socket, command, arguments) do
    with :ok <- :gen_tcp.send(socket, [Jason.encode_to_iodata!(%{execute: command, arguments: arguments}), "\n"]) do
      await_return(socket)
    end
  end

  # Events may arrive between a command and its result.
  defp await_return(socket) do
    case read(socket) do
      {:ok, %{"return" => value}} -> {:ok, value}
      {:ok, %{"error" => error}} -> {:error, error}
      {:ok, _event} -> await_return(socket)
      {:error, reason} -> {:error, reason}
    end
  end

  defp read(socket) do
    with {:ok, line} <- :gen_tcp.recv(socket, 0, @timeout) do
      Jason.decode(line)
    end
  end
end
