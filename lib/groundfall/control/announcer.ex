defmodule Groundfall.Control.Announcer do
  @moduledoc """
  Announces every change to a control plane resource on
  `Groundfall.Events`, so that views of it can refresh.
  """

  use Ash.Notifier

  @impl true
  def notify(notification) do
    Groundfall.Events.broadcast(:control, {:control_changed, notification.resource})
  end
end
