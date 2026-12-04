defmodule Groundfall.Control.Session.Defaults do
  @moduledoc """
  Fills in what a launch request left out: a generated name, the default
  template, and the agent, image and disk size from the settings. A
  template that does not exist stops the launch here, before there is
  anything to clean up.
  """

  use Ash.Resource.Change

  alias Ash.Changeset
  alias Groundfall.Names
  alias Groundfall.Settings
  alias Groundfall.Templates

  @impl true
  def change(changeset, _opts, _context) do
    template = Changeset.get_attribute(changeset, :template) || Settings.get(:template)

    changeset =
      changeset
      |> default(:name, &Names.generate/0)
      |> Changeset.force_change_attribute(:template, template)
      |> Changeset.force_change_attribute(:agent, Settings.get(:agent))
      |> Changeset.force_change_attribute(:image, Settings.get(:image))
      |> Changeset.force_change_attribute(:disk_gb, Settings.get(:disk_gb))

    case Templates.fetch(template) do
      {:ok, _template} -> changeset
      {:error, message} -> Changeset.add_error(changeset, field: :template, message: message)
    end
  end

  defp default(changeset, attribute, fun) do
    if Changeset.get_attribute(changeset, attribute),
      do: changeset,
      else: Changeset.force_change_attribute(changeset, attribute, fun.())
  end
end
