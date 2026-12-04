defmodule GroundfallWeb.Errors do
  @moduledoc "Turns whatever the control plane returned as an error into a line for a flash message."

  @spec message(term()) :: String.t()
  def message(message) when is_binary(message), do: message
  def message(%{errors: [first | _rest]}), do: message(first)
  def message(%{field: field, message: message}) when is_atom(field) and is_binary(message), do: "#{field} #{message}"
  def message(error) when is_exception(error), do: Exception.message(error)
  def message(other), do: inspect(other)
end
