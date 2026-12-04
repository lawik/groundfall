defmodule Groundfall.Events do
  @moduledoc """
  What happens in the service, announced to whoever is watching.

  The web UI subscribes to these to stay current without polling:

    * `:control` carries `{:control_changed, resource}` whenever a
      record in `Groundfall.Control` is created, changed or removed.
    * `{:activity, session}` carries `{:activity, entry}` for every
      entry `Groundfall.Activity` records for that session.
  """

  @pubsub Groundfall.PubSub

  @type topic :: :control | {:activity, String.t()}

  @spec subscribe(topic()) :: :ok
  def subscribe(topic), do: Phoenix.PubSub.subscribe(@pubsub, name(topic))

  @spec broadcast(topic(), term()) :: :ok
  def broadcast(topic, message) do
    # Nobody listens before the PubSub is up, which is the case while
    # migrations run and in scripts that only start the repo.
    if Process.whereis(@pubsub), do: Phoenix.PubSub.broadcast(@pubsub, name(topic), message)
    :ok
  end

  defp name(:control), do: "control"
  defp name({:activity, session}), do: "activity:" <> session
end
