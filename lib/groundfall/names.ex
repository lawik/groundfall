defmodule Groundfall.Names do
  @moduledoc """
  Session names: generating them and saying which ones are allowed.

  A name ends up as a hostname, a tmux session, a directory and a shell
  argument, so it is kept to lowercase letters, digits and dashes.
  """

  @adjectives ~w(
    amber arctic brisk calm crimson dusky eager fabled gentle hazy iron
    jade keen lucid mellow nimble opal pale quiet rapid silver tidal umber
    vivid wistful
  )

  @nouns ~w(
    basalt canyon delta dune esker fjord geyser glacier grotto harbor
    isthmus karst lagoon mesa moraine oasis plateau quarry ravine reef
    shoal steppe tundra valley
  )

  @reserved ~w(list ls stop start rm help config mcp rule header template ca console completion names version status logs flows)

  @doc "A random two-word name such as `dusky-moraine`."
  @spec generate() :: String.t()
  def generate(), do: "#{Enum.random(@adjectives)}-#{Enum.random(@nouns)}"

  @doc "Whether `name` can be used as a session name."
  @spec valid?(term()) :: boolean()
  def valid?(name) when is_binary(name),
    do: Regex.match?(~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/, name) and byte_size(name) <= 40 and name not in @reserved

  def valid?(_other), do: false

  @doc "Words `gnd` treats as commands, which therefore cannot name a session."
  @spec reserved() :: [String.t()]
  def reserved(), do: @reserved
end
