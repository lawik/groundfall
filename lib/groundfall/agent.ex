defmodule Groundfall.Agent do
  @moduledoc """
  What groundfall needs to know about a coding agent to run it in a VM.

  An agent module answers four questions: which files to place in the
  guest before it boots, which environment variables to set, what
  command starts (or resumes) the agent for a session, and which request
  headers the proxy should add on the agent's behalf. Nothing else in
  the system knows what a particular agent is.

  `Groundfall.Agent.Claude` is the only implementation so far.
  """

  @type context :: %{
          session: String.t(),
          workspace: Path.t(),
          ca_path: Path.t(),
          mcp_servers: [Groundfall.Control.McpServer.t()]
        }

  @type file :: {path :: Path.t(), contents :: iodata(), mode :: non_neg_integer()}

  @doc "The name the agent is selected by."
  @callback id() :: String.t()

  @doc "Files to write into the guest, by absolute path."
  @callback files(context()) :: [file()]

  @doc "Environment variables for the agent's process and login shells."
  @callback env(context()) :: [{String.t(), String.t()}]

  @doc """
  A POSIX shell script that starts the agent for the session, resuming
  an earlier conversation of the same name if there is one. It is run as
  the tmux session's command and should `exec` the agent.
  """
  @callback script(context()) :: String.t()

  @doc "Headers the proxy sets on intercepted requests: `{host_pattern, header, value}`."
  @callback header_rules() :: [{String.t(), String.t(), String.t()}]

  @agents [Groundfall.Agent.Claude]

  @doc "Every known agent."
  @spec all() :: [module()]
  def all(), do: @agents

  @doc "The agent module with the given id."
  @spec fetch(String.t()) :: {:ok, module()} | {:error, String.t()}
  def fetch(id) do
    case Enum.find(@agents, &(&1.id() == id)) do
      nil -> {:error, "unknown agent #{id}"}
      agent -> {:ok, agent}
    end
  end
end
