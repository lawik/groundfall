defmodule Groundfall.Control do
  @moduledoc """
  The control plane: sessions, settings, templates and policy, stored in SQLite.

  Everything a user or another program can ask groundfall to remember is
  an Ash resource in this domain. The data plane never reads the
  database on its own; it uses the in-memory copies kept by
  `Groundfall.Settings` and `Groundfall.Policy`, which
  `Groundfall.Control.Reloader` refreshes after every change here.
  """

  use Ash.Domain, otp_app: :groundfall, extensions: [AshAi, AshJsonApi.Domain]

  tools do
    tool :list_sessions, Groundfall.Control.Session, :read do
      description "List every session with its status (stopped, starting or running), template and sizing."
    end

    tool :launch_session, Groundfall.Control.Session, :launch do
      description """
      Create a new agent session in a VM of its own and boot it. The name
      must be free (leave it out to have one generated); use start_session
      for a session that already exists. Returns when the VM is ready.
      """
    end

    tool :start_session, Groundfall.Control.Session, :start do
      description "Boot a stopped session's VM again on its existing disk. Give the session's name."
    end

    tool :stop_session, Groundfall.Control.Session, :stop do
      description "Shut a session's VM down, keeping its disk. The agent running in it is stopped."
    end

    tool :remove_session, Groundfall.Control.Session, :remove do
      description "Stop a session and delete it and its disk for good. This cannot be undone."
    end

    tool :session_activity, Groundfall.Control.Session, :activity do
      description "Recent network activity of one session's guest: connections, relayed requests, refused lookups."
    end

    tool :list_templates, Groundfall.Control.Template, :available do
      description "List the templates sessions can be created from, with their scripts and which is the default."
    end

    tool :put_template, Groundfall.Control.Template, :put do
      description """
      Store a template: a shell script run once as root in a new session's
      VM on its first boot. Storing under an existing name replaces it.
      Sessions created afterwards get the new script.
      """
    end

    tool :delete_template, Groundfall.Control.Template, :destroy do
      description "Delete a stored template. A built-in template of the same name applies again."
    end

    tool :list_rules, Groundfall.Control.Rule, :read do
      description "List the host rules deciding which connections are intercepted (mitm), passed through or denied."
    end

    tool :put_rule, Groundfall.Control.Rule, :put do
      description """
      Set what happens to connections to hosts matching a pattern (* is a
      wildcard; the longest matching pattern wins): mitm, passthrough or
      deny. Applies to new connections in every session at once.
      """
    end

    tool :delete_rule, Groundfall.Control.Rule, :destroy do
      description "Delete a host rule, leaving matching hosts to the defaults."
    end
  end

  resources do
    resource Groundfall.Control.Session do
      define :create_session, action: :create
      define :list_sessions, action: :read
      define :get_session, action: :read, get_by: [:name]
      define :update_session, action: :update
      define :destroy_session, action: :destroy
    end

    resource Groundfall.Control.Setting do
      define :put_setting, action: :put, args: [:key, :value]
      define :list_settings, action: :read
      define :get_setting, action: :read, get_by: [:key]
      define :delete_setting, action: :destroy
    end

    resource Groundfall.Control.Rule do
      define :put_rule, action: :put, args: [:host, :action]
      define :list_rules, action: :read
      define :get_rule, action: :read, get_by: [:host]
      define :delete_rule, action: :destroy
    end

    resource Groundfall.Control.HeaderRule do
      define :put_header_rule, action: :put, args: [:host, :header, :value]
      define :list_header_rules, action: :read
      define :delete_header_rule, action: :destroy
    end

    resource Groundfall.Control.McpServer do
      define :put_mcp_server, action: :put
      define :list_mcp_servers, action: :read
      define :get_mcp_server, action: :read, get_by: [:name]
      define :delete_mcp_server, action: :destroy
    end

    resource Groundfall.Control.Template do
      define :put_template, action: :put, args: [:name, :script]
      define :list_templates, action: :read
      define :get_template, action: :read, get_by: [:name]
      define :delete_template, action: :destroy
    end

    resource Groundfall.Control.TemplateVar do
      define :put_template_var, action: :put, args: [:name, :value]
      define :list_template_vars, action: :read
      define :get_template_var, action: :read, get_by: [:name]
      define :delete_template_var, action: :destroy
    end
  end
end
