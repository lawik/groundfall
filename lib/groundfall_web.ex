defmodule GroundfallWeb do
  @moduledoc """
  The web UI: the same control plane `gnd` drives, in a browser, with a
  terminal on each session.

  `use GroundfallWeb, :live_view` and friends set a module up as the
  named kind of web module.
  """

  @spec static_paths() :: [String.t()]
  def static_paths(), do: ~w(assets favicon.ico)

  @spec router() :: Macro.t()
  def router() do
    quote do
      use Phoenix.Router, helpers: false

      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  @spec controller() :: Macro.t()
  def controller() do
    quote do
      use Phoenix.Controller, formats: [:html]

      import Plug.Conn

      unquote(verified_routes())
    end
  end

  @spec live_view() :: Macro.t()
  def live_view() do
    quote do
      use Phoenix.LiveView

      unquote(html_helpers())
    end
  end

  @spec html() :: Macro.t()
  def html() do
    quote do
      use Phoenix.Component

      import Phoenix.Controller, only: [get_csrf_token: 0]

      unquote(html_helpers())
    end
  end

  defp html_helpers() do
    quote do
      import Phoenix.HTML
      import GroundfallWeb.CoreComponents

      alias GroundfallWeb.Layouts
      alias Phoenix.LiveView.JS

      unquote(verified_routes())
    end
  end

  @spec verified_routes() :: Macro.t()
  def verified_routes() do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: GroundfallWeb.Endpoint,
        router: GroundfallWeb.Router,
        statics: GroundfallWeb.static_paths()
    end
  end

  @doc false
  defmacro __using__(which) when is_atom(which), do: apply(__MODULE__, which, [])
end
