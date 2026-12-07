defmodule GroundfallWeb.Units do
  @moduledoc "Sizes and times the way the UI prints them."

  @spec bytes(non_neg_integer() | nil) :: String.t()
  def bytes(nil), do: "-"
  def bytes(bytes) when bytes >= 1_073_741_824, do: "#{Float.round(bytes / 1_073_741_824, 1)} GB"
  def bytes(bytes) when bytes >= 1_048_576, do: "#{round(bytes / 1_048_576)} MB"
  def bytes(bytes) when bytes >= 1024, do: "#{round(bytes / 1024)} kB"
  def bytes(bytes), do: "#{bytes} B"

  @spec memory_mb(pos_integer()) :: String.t()
  def memory_mb(megabytes), do: "#{Float.round(megabytes / 1024, 1)} GB"

  @spec ago(DateTime.t() | nil) :: String.t()
  def ago(nil), do: "never"

  def ago(time) do
    case DateTime.diff(DateTime.utc_now(), time) do
      seconds when seconds < 90 -> "just now"
      seconds when seconds < 5400 -> "#{div(seconds, 60)}m ago"
      seconds when seconds < 129_600 -> "#{div(seconds, 3600)}h ago"
      seconds -> "#{div(seconds, 86_400)}d ago"
    end
  end
end
