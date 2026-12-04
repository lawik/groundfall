defmodule Groundfall.Net do
  @moduledoc """
  The addressing every guest is given.

  Each guest is alone on its own link, so they can all use the same
  addresses: the guest is `10.0.2.15`, and everything else, the DNS
  server included, appears to be behind `10.0.2.2`.
  """

  @doc "The guest's address."
  @spec guest_ip() :: <<_::32>>
  def guest_ip(), do: <<10, 0, 2, 15>>

  @doc "The address the guest uses as gateway and resolver."
  @spec gateway_ip() :: <<_::32>>
  def gateway_ip(), do: <<10, 0, 2, 2>>

  @doc """
  Whether an address is on a private, loopback or link-local network:
  somewhere a guest could reach the host's own services or its local
  network.
  """
  @spec private?(<<_::32>> | :inet.ip4_address()) :: boolean()
  def private?({a, b, c, d}), do: private?(<<a, b, c, d>>)
  def private?(<<10, _::24>>), do: true
  def private?(<<127, _::24>>), do: true
  def private?(<<172, second, _::16>>) when second in 16..31, do: true
  def private?(<<192, 168, _::16>>), do: true
  def private?(<<169, 254, _::16>>), do: true
  def private?(<<100, second, _::16>>) when second in 64..127, do: true
  def private?(<<0, _::24>>), do: true
  def private?(_public), do: false

  @doc """
  Whether `address` and `port` are where this service's own web UI and
  API listen. Guests are never let through to it, whatever the policy
  says: it has no login, and from there a guest could open a shell in
  every other session and rewrite the rules that confine it.
  """
  @spec control_plane?(<<_::32>> | :inet.ip4_address(), :inet.port_number()) :: boolean()
  def control_plane?(<<a, b, c, d>>, port), do: control_plane?({a, b, c, d}, port)

  def control_plane?(address, port) do
    port == Groundfall.Settings.get(:web_port) and (match?({127, _, _, _}, address) or host_address?(address))
  end

  defp host_address?(address) do
    case :inet.getifaddrs() do
      {:ok, interfaces} ->
        Enum.any?(interfaces, fn {_name, options} -> address in Keyword.get_values(options, :addr) end)

      {:error, _reason} ->
        true
    end
  end

  @doc "The link MTU."
  @spec mtu() :: pos_integer()
  def mtu(), do: 1500
end
