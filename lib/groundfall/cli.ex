defmodule Groundfall.Cli do
  @moduledoc """
  The `gnd` command line, implemented on the service's side.

  The script users run only forwards its arguments here and prints what
  comes back, so every command lives in this module, where it can use
  the control plane directly.
  """

  alias Groundfall.Control
  alias Groundfall.Names
  alias Groundfall.Paths
  alias Groundfall.Proxy.CA
  alias Groundfall.Sessions
  alias Groundfall.Settings
  alias Groundfall.Templates
  alias Groundfall.Vmm

  @type result :: {:ok, iodata()} | {:exec, Path.t()} | {:error, String.t()}

  @usage """
  usage: gnd [name] [--template <t>]    attach to a session, creating it if needed
         gnd run <name> <command...>    run a command in a session's VM
         gnd list                       sessions, most recently used first
         gnd stop <name>                shut a session's VM down, keeping its disk
         gnd rm <name>                  delete a session and its disk
         gnd console <name>             the VM's serial console (Ctrl-] leaves)
         gnd config [set <key> <value> | unset <key>]
         gnd rule [set <host> mitm|passthrough|deny | rm <host>]
         gnd header [set <host> <header> <value> | rm <host> <header>]
         gnd template [show <name> | set <name> <file> | rm <name> | default <name>]
         gnd template var [set <NAME> <value> | rm <NAME>]
         gnd mcp [add <name> --url <url> [--sse] | add <name> -- <command...> | rm <name>]
         gnd ca                         path of the CA certificate guests trust
         gnd completion bash|zsh
  """

  @doc """
  Runs one command line. `log` is called with progress messages while a
  slow command is under way.
  """
  @spec run([String.t()], (String.t() -> :ok)) :: result()
  def run(args, log \\ fn _text -> :ok end)

  def run([], log), do: attach(nil, nil, log)
  def run(["--template", template], log), do: attach(nil, template, log)
  def run([name, "--template", template], log), do: named(name, template, log)
  def run(["--template", template, name], log), do: named(name, template, log)
  def run(["help"], _log), do: {:ok, @usage}
  def run(["--help"], _log), do: {:ok, @usage}
  def run(["list"], _log), do: {:ok, list()}
  def run(["ls"], _log), do: {:ok, list()}
  def run(["names"], _log), do: {:ok, Enum.map(Sessions.list(), &[&1.name, "\n"])}
  def run(["ensure", name], log), do: attach(name, nil, log)
  def run(["stop", name], _log), do: done(Sessions.stop(name), "stopped #{name}")
  def run(["rm", name], _log), do: done(Sessions.remove(name), "removed #{name}")
  def run(["console", name], _log), do: console(name)
  def run(["ca"], _log), do: {:ok, [CA.certificate_path(), "\n"]}
  def run(["config" | rest], _log), do: config(rest)
  def run(["rule" | rest], _log), do: rule(rest)
  def run(["header" | rest], _log), do: header(rest)
  def run(["mcp" | rest], _log), do: mcp(rest)
  def run(["template" | rest], _log), do: template(rest)
  def run([name], log), do: named(name, nil, log)
  def run(_other, _log), do: {:error, "unrecognized command\n#{@usage}"}

  defp named(name, template, log) do
    cond do
      Names.valid?(name) -> attach(name, template, log)
      name in Names.reserved() -> {:error, "#{name} needs more arguments\n#{@usage}"}
      true -> {:error, "session names are lowercase letters, digits and dashes"}
    end
  end

  defp attach(name, template, log) do
    name = name || Names.generate()

    case Control.get_session(name) do
      {:ok, %{status: :running}} -> :ok
      {:ok, _stopped} -> log.("gnd: starting #{name}")
      {:error, _new} -> log.("gnd: creating session #{name} from template #{template || Settings.get(:template)}")
    end

    opts = if template, do: [template: template], else: []
    with {:ok, _session, script} <- Sessions.ensure(name, opts), do: {:exec, script}
  end

  defp done(:ok, message), do: {:ok, [message, "\n"]}
  defp done({:error, message}, _message), do: {:error, message}

  defp list() do
    rows =
      for session <- Sessions.list() do
        {cpus, memory_mb} = Sessions.resources(session)

        [
          session.name,
          Atom.to_string(session.status),
          session.agent,
          session.template || "-",
          "#{cpus} cpu",
          "#{Float.round(memory_mb / 1024, 1)} GB",
          ago(session.last_attached_at)
        ]
      end

    if rows == [],
      do: "no sessions; run gnd to start one\n",
      else: table([~w(NAME STATUS AGENT TEMPLATE CPUS MEMORY USED) | rows])
  end

  defp ago(nil), do: "never"

  defp ago(time) do
    case DateTime.diff(DateTime.utc_now(), time) do
      seconds when seconds < 90 -> "just now"
      seconds when seconds < 5400 -> "#{div(seconds, 60)}m ago"
      seconds when seconds < 129_600 -> "#{div(seconds, 3600)}h ago"
      seconds -> "#{div(seconds, 86_400)}d ago"
    end
  end

  defp console(name) do
    with {:ok, session} <- Sessions.fetch(name) do
      dir = Paths.session(session.name)
      path = Path.join(dir, "console")

      File.write!(
        path,
        "#!/bin/sh\necho 'gnd: serial console of #{name}, Ctrl-] to leave' >&2\nexec #{Vmm.impl().console_command(dir)}\n"
      )

      File.chmod!(path, 0o700)
      {:exec, path}
    end
  end

  ## Settings

  defp config([]) do
    rows =
      for {key, {type, default, doc}} <- Enum.sort(Settings.definitions()) do
        value =
          case {type, Settings.get(key)} do
            {_type, nil} -> "-"
            {:secret, _value} -> "(set)"
            {_type, value} -> to_string(value)
          end

        [Atom.to_string(key), value, if(Settings.get(key) == default, do: "", else: "*"), doc]
      end

    {:ok, table([["SETTING", "VALUE", "", ""] | rows])}
  end

  defp config(["set", key, value]), do: done(Settings.put(key, value), "#{key} set; #{takes_effect(key)}")

  defp config(["unset", key]), do: done(Settings.delete(key), "#{key} back to its default")
  defp config(_other), do: {:error, "usage: gnd config [set <key> <value> | unset <key>]"}

  defp takes_effect("web" <> _rest), do: "the web UI picks it up when the service next starts"
  defp takes_effect(key) when key in ~w(tls http other allow_private_networks), do: "it applies to new connections"
  defp takes_effect("capture" <> _rest), do: "it applies to new requests; the Traffic page shows them"
  defp takes_effect(_key), do: "sessions pick it up when they next start"

  ## Policy

  defp rule([]) do
    rows = for rule <- Enum.sort_by(Control.list_rules!(), & &1.host), do: [rule.host, Atom.to_string(rule.action)]

    defaults = for kind <- [:tls, :http, :other], do: ["(any #{kind})", Atom.to_string(Settings.get(kind))]
    {:ok, table([~w(HOST ACTION) | rows ++ defaults])}
  end

  defp rule(["set", host, action]) when action in ~w(mitm passthrough deny) do
    Control.put_rule!(String.downcase(host), String.to_existing_atom(action))
    {:ok, "#{host}: #{action}\n"}
  end

  defp rule(["rm", host]) do
    case Control.get_rule(host) do
      {:ok, rule} -> done(Control.delete_rule(rule), "removed rule for #{host}")
      {:error, _none} -> {:error, "no rule for #{host}"}
    end
  end

  defp rule(_other), do: {:error, "usage: gnd rule [set <host> mitm|passthrough|deny | rm <host>]"}

  defp header([]) do
    rows = for rule <- Control.list_header_rules!(), do: [rule.host, rule.header, "(set)"]
    {:ok, if(rows == [], do: "no header rules\n", else: table([~w(HOST HEADER VALUE) | rows]))}
  end

  defp header(["set", host, name, value]) do
    Control.put_header_rule!(String.downcase(host), String.downcase(name), value)
    {:ok, "requests to #{host} get #{String.downcase(name)} set by the proxy\n"}
  end

  defp header(["rm", host, name]) do
    case Enum.find(Control.list_header_rules!(), &(&1.host == host and &1.header == String.downcase(name))) do
      nil -> {:error, "no such header rule"}
      rule -> done(Control.delete_header_rule(rule), "removed")
    end
  end

  defp header(_other), do: {:error, "usage: gnd header [set <host> <header> <value> | rm <host> <header>]"}

  ## Templates

  defp template([]) do
    default = Settings.get(:template)

    rows =
      for template <- Templates.list() do
        [template.name, Atom.to_string(template.source), if(template.name == default, do: "default", else: "")]
      end

    missing =
      if Enum.any?(rows, &(hd(&1) == default)),
        do: [],
        else: ["\nthe default template, #{default}, does not exist: new sessions cannot be created\n"]

    {:ok, [table([["NAME", "SOURCE", ""] | rows]), missing]}
  end

  defp template(["show", name]) do
    with {:ok, template} <- Templates.fetch(name), do: {:ok, template.script}
  end

  defp template(["set", name, script]) do
    case Control.put_template(name, script) do
      {:ok, template} -> {:ok, "#{template.name} stored; sessions created from now on get it\n"}
      {:error, error} -> {:error, error_message(error)}
    end
  end

  defp template(["rm", name]) do
    case Control.get_template(name) do
      {:ok, template} ->
        note =
          if Templates.builtin?(name), do: "removed #{name}; the built-in one applies again", else: "removed #{name}"

        done(Control.delete_template(template), note)

      {:error, _none} ->
        if Templates.builtin?(name),
          do: {:error, "#{name} is built in; store a template of the same name to replace it"},
          else: {:error, "no template named #{name}"}
    end
  end

  defp template(["default", name]) do
    with {:ok, template} <- Templates.fetch(name),
         do: done(Settings.put("template", template.name), "new sessions are set up from #{template.name}")
  end

  defp template(["var"]) do
    rows = for var <- Enum.sort_by(Control.list_template_vars!(), & &1.name), do: [var.name, var.value]
    {:ok, if(rows == [], do: "no template variables\n", else: table([~w(NAME VALUE) | rows]))}
  end

  defp template(["var", "set", name, value]) do
    case Control.put_template_var(name, value) do
      {:ok, var} -> {:ok, "#{var.name} set; templates see it in sessions created from now on\n"}
      {:error, error} -> {:error, error_message(error)}
    end
  end

  defp template(["var", "rm", name]) do
    case Control.get_template_var(name) do
      {:ok, var} -> done(Control.delete_template_var(var), "removed #{name}")
      {:error, _none} -> {:error, "no template variable named #{name}"}
    end
  end

  defp template(_other) do
    {:error,
     "usage: gnd template [show <name> | set <name> <file> | rm <name> | default <name>]\n" <>
       "       gnd template var [set <NAME> <value> | rm <NAME>]"}
  end

  defp error_message(%{errors: [first | _rest]}), do: Exception.message(first)
  defp error_message(error), do: Exception.message(error)

  ## MCP servers

  defp mcp([]) do
    rows =
      for server <- Enum.sort_by(Control.list_mcp_servers!(), & &1.name) do
        target = if server.transport == :stdio, do: Enum.join([server.command | server.args], " "), else: server.url
        [server.name, Atom.to_string(server.transport), target]
      end

    {:ok, if(rows == [], do: "no MCP servers\n", else: table([~w(NAME TRANSPORT TARGET) | rows]))}
  end

  defp mcp(["add", name, "--url", url | flags]) when flags in [[], ["--sse"]] do
    transport = if flags == [], do: :http, else: :sse
    put_mcp(%{name: name, transport: transport, url: url})
  end

  defp mcp(["add", name, "--", command | args]),
    do: put_mcp(%{name: name, transport: :stdio, command: command, args: args})

  defp mcp(["rm", name]) do
    case Control.get_mcp_server(name) do
      {:ok, server} -> done(Control.delete_mcp_server(server), "removed #{name}")
      {:error, _none} -> {:error, "no MCP server named #{name}"}
    end
  end

  defp mcp(_other),
    do: {:error, "usage: gnd mcp [add <name> --url <url> [--sse] | add <name> -- <command...> | rm <name>]"}

  defp put_mcp(attributes) do
    case Control.put_mcp_server(attributes) do
      {:ok, server} -> {:ok, "#{server.name} added; sessions get it when they next start\n"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  defp table(rows) do
    widths =
      rows
      |> Enum.zip_with(& &1)
      |> Enum.map(fn column -> column |> Enum.map(&String.length/1) |> Enum.max() end)

    for row <- rows do
      line = row |> Enum.zip(widths) |> Enum.map_join("  ", fn {cell, width} -> String.pad_trailing(cell, width) end)
      [String.trim_trailing(line), "\n"]
    end
  end
end
