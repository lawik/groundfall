defmodule Groundfall.NetHooks do
  @moduledoc """
  What Groundfall tells the data plane (`Horizon`): the policy and
  settings in its database, and its events.
  """

  @behaviour Horizon.Hooks

  alias Groundfall.Events
  alias Groundfall.Policy
  alias Groundfall.Settings

  @impl true
  defdelegate decide(session, kind, host, port), to: Policy

  @impl true
  defdelegate apply_headers(headers, session, host), to: Policy

  @impl true
  defdelegate injected_headers(session, host), to: Policy

  @impl true
  defdelegate injected_values(session, host), to: Policy

  @impl true
  def setting(key), do: Settings.get(key)

  # The web UI and API have no login, and from there a guest could open
  # a shell in every other session and rewrite the rules that confine it.
  @impl true
  def control_plane?(address, port) do
    port == Settings.get(:web_port) and (match?({127, _, _, _}, address) or Horizon.Net.host_address?(address))
  end

  @impl true
  defdelegate broadcast(topic, message), to: Events
end
