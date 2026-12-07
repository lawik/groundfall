defmodule Groundfall.Settings do
  @moduledoc """
  Typed access to the settings stored in the database.

  Settings are strings in SQLite (`Groundfall.Control.Setting`); this
  module knows each one's type and default. Values are cached, and the
  cache is rebuilt whenever a setting changes.
  """

  alias Groundfall.Control

  @definitions %{
    cpus: {:integer, nil, "vCPUs per VM; unset means every host core"},
    memory_mb: {:integer, nil, "memory ceiling per VM in MB; unset means half of the host's"},
    disk_gb: {:integer, 40, "size a session disk can grow to, in GB"},
    image: {:string, "alpine", "guest image new sessions boot"},
    agent: {:string, "claude", "agent new sessions run"},
    template: {:string, "default", "template new sessions are set up from"},
    tls: {:action, :mitm, "what to do with TLS connections no rule matches"},
    http: {:action, :mitm, "what to do with plain HTTP connections no rule matches"},
    other: {:action, :passthrough, "what to do with any other TCP connection no rule matches"},
    allow_private_networks: {:boolean, false, "let passed-through connections reach private and loopback addresses"},
    capture_traffic: {:boolean, false, "keep whole requests and responses of intercepted traffic, in memory"},
    capture_body_kb: {:integer, 1024, "how much of each request and response body capture keeps, in kB"},
    capture_memory_mb: {:integer, 256, "memory capture may use before it drops the oldest exchanges, in MB"},
    web: {:boolean, true, "serve the web UI (applies when the service starts)"},
    web_bind: {:string, "127.0.0.1", "address the web UI listens on"},
    web_port: {:integer, 4455, "port the web UI listens on"},
    web_hosts: {:string, "", "extra host names the web UI answers to, comma separated"},
    claude_remote_control: {:boolean, false, "start Claude Code with --remote-control"},
    claude_oauth_token: {:secret, nil, "token from `claude setup-token`, added to API requests by the proxy"}
  }

  @type key :: atom()

  @doc "Every setting with its type, default and description."
  @spec definitions() :: %{key() => {atom(), term(), String.t()}}
  def definitions(), do: @definitions

  @doc "The current value of `key`, or its default."
  @spec get(key()) :: term()
  def get(key) do
    {type, default, _doc} = Map.fetch!(@definitions, key)

    case cached() do
      %{^key => raw} -> cast!(type, raw)
      _unset -> default
    end
  end

  @doc "Stores `value` for the setting named `name`, after checking it."
  @spec put(String.t(), String.t()) :: :ok | {:error, String.t()}
  def put(name, value) do
    with {:ok, key} <- key(name),
         {type, _default, _doc} = Map.fetch!(@definitions, key),
         {:ok, _cast} <- cast(type, value),
         {:ok, _setting} <- Control.put_setting(name, value) do
      :ok
    else
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  @doc "Returns `name` to its default."
  @spec delete(String.t()) :: :ok | {:error, String.t()}
  def delete(name) do
    with {:ok, _key} <- key(name) do
      case Control.get_setting(name) do
        {:ok, setting} -> Control.delete_setting!(setting)
        {:error, _not_set} -> :ok
      end

      :ok
    end
  end

  @doc "The key for a setting name, if there is such a setting."
  @spec key(String.t()) :: {:ok, key()} | {:error, String.t()}
  def key(name) do
    case Enum.find(Map.keys(@definitions), &(Atom.to_string(&1) == name)) do
      nil -> {:error, "unknown setting #{name}"}
      key -> {:ok, key}
    end
  end

  @doc "Rebuilds the cache from the database."
  @spec reload() :: :ok
  def reload() do
    values =
      for setting <- Control.list_settings!(), {:ok, key} <- [key(setting.key)], into: %{} do
        {key, setting.value}
      end

    :persistent_term.put(__MODULE__, values)
  end

  defp cached(), do: :persistent_term.get(__MODULE__, %{})

  defp cast!(type, raw) do
    {:ok, value} = cast(type, raw)
    value
  end

  defp cast(:integer, raw) do
    case Integer.parse(raw) do
      {value, ""} when value > 0 -> {:ok, value}
      _other -> {:error, "expected a positive whole number"}
    end
  end

  defp cast(:boolean, raw) when raw in ["true", "on", "yes", "1"], do: {:ok, true}
  defp cast(:boolean, raw) when raw in ["false", "off", "no", "0"], do: {:ok, false}
  defp cast(:boolean, _raw), do: {:error, "expected true or false"}
  defp cast(:action, raw) when raw in ["mitm", "passthrough", "deny"], do: {:ok, String.to_existing_atom(raw)}
  defp cast(:action, _raw), do: {:error, "expected mitm, passthrough or deny"}
  defp cast(type, raw) when type in [:string, :secret], do: {:ok, raw}
end
