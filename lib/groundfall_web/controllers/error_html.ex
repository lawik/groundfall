defmodule GroundfallWeb.ErrorHTML do
  @moduledoc "Error pages: the status line and nothing else."

  @spec render(String.t(), map()) :: String.t()
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end
