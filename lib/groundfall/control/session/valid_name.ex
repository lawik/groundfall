defmodule Groundfall.Control.Session.ValidName do
  @moduledoc """
  Rejects session names that are not safe as hostnames and shell words,
  or that `gnd` would read as a command.
  """

  use Ash.Resource.Validation

  @impl true
  def validate(changeset, _opts, _context) do
    if Groundfall.Names.valid?(Ash.Changeset.get_attribute(changeset, :name)) do
      :ok
    else
      {:error, field: :name, message: "must be lowercase letters, digits and dashes, and not a gnd command"}
    end
  end
end
