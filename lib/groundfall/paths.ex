defmodule Groundfall.Paths do
  @moduledoc """
  Where groundfall keeps things on the host.

  Everything lives under one directory: `$GROUNDFALL_HOME`, or
  `$XDG_DATA_HOME/groundfall`, or `~/.local/share/groundfall`.

  Session directories sit under the short name `s/` because the unix
  sockets inside them are subject to the platform's path limit (104
  bytes on macOS, 108 on Linux).
  """

  @doc "The data directory."
  @spec home() :: Path.t()
  def home() do
    Application.get_env(:groundfall, :home) ||
      System.get_env("GROUNDFALL_HOME") ||
      Path.join(System.get_env("XDG_DATA_HOME") || Path.expand("~/.local/share"), "groundfall")
  end

  @doc "The SQLite database."
  @spec database() :: Path.t()
  def database(), do: Path.join(home(), "groundfall.db")

  @doc "The unix socket the control API listens on."
  @spec control_socket() :: Path.t()
  def control_socket(), do: System.get_env("GROUNDFALL_SOCKET") || Path.join(home(), "gnd.sock")

  @doc "The directory holding everything belonging to session `name`."
  @spec session(String.t()) :: Path.t()
  def session(name), do: Path.join([home(), "s", name])

  @doc "The directory of guest image `name`."
  @spec image(String.t()) :: Path.t()
  def image(name), do: Path.join([home(), "images", name])
end
