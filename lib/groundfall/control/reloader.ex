defmodule Groundfall.Control.Reloader do
  @moduledoc """
  Refreshes the data plane's in-memory settings and policy whenever a
  resource they are built from changes.
  """

  use Ash.Notifier

  @impl true
  def notify(_notification) do
    Groundfall.Settings.reload()
    Groundfall.Policy.reload()
    :ok
  end
end
