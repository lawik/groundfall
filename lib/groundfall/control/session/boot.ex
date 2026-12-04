defmodule Groundfall.Control.Session.Boot do
  @moduledoc """
  Boots a session's VM once its record has been written, and has the
  action return only when the VM is ready.
  """

  use Ash.Resource.Change

  alias Ash.Error.Changes.InvalidChanges
  alias Groundfall.Sessions

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, session ->
      case Sessions.boot(session) do
        {:ok, session, _attach} -> {:ok, session}
        {:error, message} -> {:error, InvalidChanges.exception(message: message)}
      end
    end)
  end
end
