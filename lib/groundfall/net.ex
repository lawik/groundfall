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

  @doc "The link MTU."
  @spec mtu() :: pos_integer()
  def mtu(), do: 1500
end
