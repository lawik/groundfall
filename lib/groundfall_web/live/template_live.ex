defmodule GroundfallWeb.TemplateLive do
  @moduledoc """
  Templates and their variables: the scripts new sessions are set up
  with, which of them is the default, and what they are told.
  """

  use GroundfallWeb, :live_view

  alias Groundfall.Control
  alias Groundfall.Events
  alias Groundfall.Settings
  alias Groundfall.Templates
  alias GroundfallWeb.Errors

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe(:control)
    {:ok, socket |> assign(:page_title, "Templates") |> load()}
  end

  defp load(socket) do
    socket
    |> assign(:templates, Templates.list())
    |> assign(:default, Settings.get(:template))
    |> assign(:vars, Enum.sort_by(Control.list_template_vars!(), & &1.name))
  end

  @impl true
  def handle_params(%{"new" => _any}, _uri, socket),
    do: {:noreply, assign(socket, :current, %{name: "", script: "set -eu\n", source: :new})}

  def handle_params(params, _uri, socket) do
    name = params["name"] || socket.assigns.default

    case Templates.fetch(name) do
      {:ok, template} ->
        {:noreply, assign(socket, :current, template)}

      {:error, _missing} when is_map_key(params, "name") ->
        {:noreply, socket |> put_flash(:error, "No template named #{name}") |> push_patch(to: ~p"/templates")}

      {:error, _missing} ->
        {:noreply, assign(socket, :current, List.first(socket.assigns.templates))}
    end
  end

  @impl true
  def handle_event("save", %{"name" => name, "script" => script}, socket) do
    # Browsers submit textareas with CRLF line ends, which a shell
    # takes as part of each command.
    case Control.put_template(String.trim(name), String.replace(script, "\r\n", "\n")) do
      {:ok, template} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{template.name} saved. Sessions created from now on get it.")
         |> load()
         |> push_patch(to: ~p"/templates/#{template.name}")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Could not save: #{Errors.message(error)}")}
    end
  end

  def handle_event("make-default", %{"name" => name}, socket) do
    case Settings.put("template", name) do
      :ok -> {:noreply, socket |> put_flash(:info, "New sessions are set up from #{name}") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("delete", %{"name" => name}, socket) do
    with {:ok, template} <- Control.get_template(name),
         :ok <- Control.delete_template(template) do
      note = if Templates.builtin?(name), do: "#{name} is the built-in one again", else: "#{name} removed"
      {:noreply, socket |> put_flash(:info, note) |> load() |> push_patch(to: ~p"/templates")}
    else
      {:error, error} -> {:noreply, put_flash(socket, :error, "Could not remove: #{Errors.message(error)}")}
    end
  end

  def handle_event("set-var", %{"name" => name, "value" => value}, socket) do
    case Control.put_template_var(String.trim(name), value) do
      {:ok, _var} -> {:noreply, load(socket)}
      {:error, error} -> {:noreply, put_flash(socket, :error, "Could not set: #{Errors.message(error)}")}
    end
  end

  def handle_event("remove-var", %{"name" => name}, socket) do
    with {:ok, var} <- Control.get_template_var(name), do: Control.delete_template_var(var)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_info({:control_changed, _resource}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div>
        <h1 class="text-xl font-semibold">Templates</h1>
        <p class="text-sm text-base-content/60">
          A template is a shell script run once, as root, in a new session's VM the first time it is up.
          Changing one affects sessions created afterwards.
        </p>
      </div>

      <div
        :if={not Enum.any?(@templates, &(&1.name == @default))}
        id="default-missing"
        role="alert"
        class="alert alert-error"
      >
        <.icon name="hero-exclamation-triangle" class="size-5" />
        <span>
          The default template, <span class="font-mono">{@default}</span>, does not exist, so new sessions
          cannot be created. Pick another as the default or store one under that name.
        </span>
      </div>

      <div class="grid gap-4 md:grid-cols-[14rem_1fr]">
        <nav>
          <ul id="templates" class="menu menu-sm bg-base-100 border border-base-300 rounded-box w-full">
            <li :for={template <- @templates}>
              <.link
                patch={~p"/templates/#{template.name}"}
                id={"template-#{template.name}"}
                class={[@current && @current.name == template.name && @current.source != :new && "menu-active"]}
              >
                <span class="font-mono flex-1">{template.name}</span>
                <span :if={template.name == @default} class="badge badge-xs badge-primary">default</span>
                <span :if={template.source == :builtin} class="badge badge-xs badge-ghost">built in</span>
              </.link>
            </li>
            <li>
              <.link patch={~p"/templates?new=1"} id="new-template">
                <.icon name="hero-plus" class="size-4" /> New template
              </.link>
            </li>
          </ul>
        </nav>

        <form :if={@current} id="template-form" phx-submit="save" class="flex flex-col gap-2 min-w-0">
          <div class="flex flex-wrap items-end gap-2">
            <div class="flex-1 min-w-40">
              <label for="template-name" class="text-xs font-medium block">Name</label>
              <input
                type="text"
                id="template-name"
                name="name"
                value={@current.name}
                readonly={@current.source != :new}
                required
                pattern="[a-z0-9]+(-[a-z0-9]+)*"
                autocomplete="off"
                class="input input-sm w-full font-mono"
              />
            </div>
            <button
              :if={@current.source != :new and @current.name != @default}
              type="button"
              id="make-default"
              phx-click="make-default"
              phx-value-name={@current.name}
              class="btn btn-sm btn-outline"
            >
              Make default
            </button>
            <button
              :if={@current.source == :stored}
              type="button"
              id="delete-template"
              phx-click="delete"
              phx-value-name={@current.name}
              class="btn btn-sm btn-ghost text-error"
              data-confirm={
                if Templates.builtin?(@current.name),
                  do: "Discard your version of #{@current.name} and go back to the built-in one?",
                  else: "Remove the template #{@current.name}?"
              }
            >
              {if Templates.builtin?(@current.name), do: "Revert to built in", else: "Remove"}
            </button>
            <button id="save-template" class="btn btn-sm btn-primary">Save</button>
          </div>
          <textarea
            id={"template-script-#{@current.name}"}
            name="script"
            rows="24"
            spellcheck="false"
            class="textarea w-full font-mono text-xs leading-relaxed"
          >{@current.script}</textarea>
          <p class="text-xs text-base-content/60">
            Runs in the workspace with <code>GND_SESSION</code>, <code>GND_WORKSPACE</code>, <code>GND_AGENT</code>,
            <code>GND_TEMPLATE</code> and the variables below in its environment. If it fails the session
            does not open and the script runs again from the top on the next start.
          </p>
        </form>
      </div>

      <section class="card border border-base-300 bg-base-100">
        <div class="card-body p-4 gap-2">
          <h2 class="font-medium">Variables</h2>
          <p class="text-xs text-base-content/60">
            Every template sees these. They end up inside the guest, so they are no place for secrets;
            those belong in a header rule under Policy.
          </p>
          <table :if={@vars != []} class="table table-sm" id="template-vars">
            <tbody>
              <tr :for={var <- @vars} id={"var-#{var.name}"}>
                <td class="font-mono w-56">{var.name}</td>
                <td class="font-mono break-all">{var.value}</td>
                <td class="w-10 text-right">
                  <button
                    phx-click="remove-var"
                    phx-value-name={var.name}
                    class="btn btn-xs btn-ghost btn-square"
                    aria-label={"Remove #{var.name}"}
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
          <form id="var-form" phx-submit="set-var" class="flex flex-wrap items-end gap-2">
            <input
              type="text"
              name="name"
              placeholder="NAME"
              required
              pattern="[A-Za-z_][A-Za-z0-9_]*"
              autocomplete="off"
              class="input input-sm w-56 font-mono"
            />
            <input type="text" name="value" placeholder="value" autocomplete="off" class="input input-sm flex-1 font-mono" />
            <button class="btn btn-sm">Set</button>
          </form>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
