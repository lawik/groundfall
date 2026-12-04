defmodule GroundfallWeb.SessionComponents do
  @moduledoc "Pieces the session views share."

  use Phoenix.Component

  alias GroundfallWeb.Units

  attr(:status, :atom, required: true)
  attr(:busy, :string, default: nil, doc: "an operation under way from this page, which wins over the status")

  @spec status_badge(map()) :: Phoenix.LiveView.Rendered.t()
  def status_badge(assigns) do
    ~H"""
    <span class={[
      "badge badge-sm gap-1",
      cond do
        @busy -> "badge-warning"
        @status == :running -> "badge-success"
        @status == :starting -> "badge-warning"
        true -> "badge-neutral"
      end
    ]}>
      <span :if={@busy || @status == :starting} class="loading loading-spinner loading-xs"></span>
      {@busy || @status}
    </span>
    """
  end

  attr(:usage, :map, required: true)
  attr(:ceiling_mb, :integer, required: true)

  @doc "Host memory the VM holds against its ceiling, and what its disk takes."
  @spec usage(map()) :: Phoenix.LiveView.Rendered.t()
  def usage(assigns) do
    assigns = assign(assigns, :percent, percent(assigns.usage.memory_bytes, assigns.ceiling_mb))

    ~H"""
    <div class="flex flex-col gap-1 text-xs">
      <div class="flex items-center gap-2">
        <span class="w-14 shrink-0 text-base-content/60">Memory</span>
        <progress
          class={["progress h-1.5 flex-1", color(@percent), !@usage.memory_bytes && "opacity-40"]}
          value={@percent}
          max="100"
        >
        </progress>
        <span class="w-36 shrink-0 text-right tabular-nums">
          <%= if @usage.memory_bytes do %>
            {Units.bytes(@usage.memory_bytes)} of {Units.memory_mb(@ceiling_mb)}
          <% else %>
            up to {Units.memory_mb(@ceiling_mb)}
          <% end %>
        </span>
      </div>
      <div class="flex items-center gap-2">
        <span class="w-14 shrink-0 text-base-content/60">Disk</span>
        <span class="flex-1"></span>
        <span class="w-36 shrink-0 text-right tabular-nums">{Units.bytes(@usage.disk_bytes)} written</span>
      </div>
    </div>
    """
  end

  defp percent(nil, _ceiling_mb), do: 0
  defp percent(bytes, ceiling_mb), do: min(round(bytes / (ceiling_mb * 1_048_576) * 100), 100)

  defp color(percent) when percent >= 90, do: "progress-error"
  defp color(percent) when percent >= 75, do: "progress-warning"
  defp color(_percent), do: "progress-success"
end
