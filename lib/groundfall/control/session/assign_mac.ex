defmodule Groundfall.Control.Session.AssignMac do
  @moduledoc """
  Gives a new session's VM a MAC address that stays with it for life.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    <<a, b, c>> = :crypto.strong_rand_bytes(3)
    mac = Enum.map_join([0x52, 0x54, 0x00, a, b, c], ":", &(&1 |> Integer.to_string(16) |> String.pad_leading(2, "0")))
    Ash.Changeset.force_change_attribute(changeset, :mac, String.downcase(mac))
  end
end
