defmodule Groundfall.Policy do
  @moduledoc """
  What guests may reach, and what gets changed on the way.

  The control plane owns the policy: rules live in the database and are
  edited through `Groundfall.Control`. The data plane asks this module on
  every connection and every request, so answers come from a compiled
  copy held in memory, rebuilt whenever a rule changes.

  A rule matches a hostname pattern, where `*` stands for any run of
  characters (`*.example.com`, or just `*`). When several match, the
  longest pattern wins. With no match the per-kind default from
  `Groundfall.Settings` applies.
  """

  alias Groundfall.Control
  alias Groundfall.Settings

  @type action :: :mitm | :passthrough | :deny
  @type kind :: :tls | :http | :unknown | :dns

  @doc "What to do with a connection of `kind` to `host`."
  @spec decide(String.t() | nil, kind(), String.t() | nil, :inet.port_number()) :: action() | :allow
  def decide(_session, kind, host, _port) do
    case host && match(compiled().rules, host) do
      nil -> default(kind)
      :deny -> :deny
      _action when kind == :dns -> :allow
      action -> action
    end
  end

  defp default(:tls), do: Settings.get(:tls)
  defp default(:http), do: Settings.get(:http)
  defp default(:unknown), do: Settings.get(:other)
  defp default(:dns), do: :allow

  @doc """
  Applies the header rules for `host` to a request's headers.

  This is how credentials stay on the host: the guest sends a request
  with a placeholder or nothing at all, and the real header is set here,
  after the guest can no longer see it.
  """
  @spec apply_headers([{String.t(), String.t()}], String.t() | nil, String.t()) :: [{String.t(), String.t()}]
  def apply_headers(headers, _session, host) do
    for {pattern, name, value} <- compiled().headers, Regex.match?(pattern, host), reduce: headers do
      headers -> [{name, value} | List.keydelete(headers, name, 0)]
    end
  end

  @doc "The names of the headers `apply_headers/3` sets for `host`."
  @spec injected_headers(String.t() | nil, String.t()) :: [String.t()]
  def injected_headers(_session, host) do
    for {pattern, name, _value} <- compiled().headers, Regex.match?(pattern, host), uniq: true, do: name
  end

  @doc "The values `apply_headers/3` sets for `host`, so that they can be blanked out wherever they would be shown."
  @spec injected_values(String.t() | nil, String.t()) :: [String.t()]
  def injected_values(_session, host) do
    for {pattern, _name, value} <- compiled().headers, Regex.match?(pattern, host), uniq: true, do: value
  end

  @doc """
  The header rules that come with agents rather than from the database,
  as `{host, header}`: what the proxy adds for them, without the values.
  """
  @spec agent_header_rules() :: [{String.t(), String.t()}]
  def agent_header_rules() do
    for agent <- Groundfall.Agent.all(), {host, name, _value} <- agent.header_rules(), do: {host, name}
  end

  @doc "Rebuilds the in-memory policy from the database."
  @spec reload() :: :ok
  def reload() do
    rules =
      Control.list_rules!()
      |> Enum.sort_by(&(-String.length(&1.host)))
      |> Enum.map(&{compile(&1.host), &1.action})

    stored =
      for rule <- Control.list_header_rules!(), do: {compile(rule.host), String.downcase(rule.header), rule.value}

    :persistent_term.put(__MODULE__, %{rules: rules, headers: stored ++ agent_headers()})
  end

  defp agent_headers() do
    for agent <- Groundfall.Agent.all(), {host, name, value} <- agent.header_rules() do
      {compile(host), name, value}
    end
  end

  defp compiled(), do: :persistent_term.get(__MODULE__, %{rules: [], headers: []})

  defp match(rules, host) do
    Enum.find_value(rules, fn {pattern, action} -> if Regex.match?(pattern, host), do: action end)
  end

  defp compile(pattern) do
    source = pattern |> String.downcase() |> Regex.escape() |> String.replace("\\*", ".*")
    Regex.compile!("\\A#{source}\\z")
  end
end
