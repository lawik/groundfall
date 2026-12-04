defmodule Groundfall.Control do
  @moduledoc """
  The control plane: sessions, settings, templates and policy, stored in SQLite.

  Everything a user or another program can ask groundfall to remember is
  an Ash resource in this domain. The data plane never reads the
  database on its own; it uses the in-memory copies kept by
  `Groundfall.Settings` and `Groundfall.Policy`, which
  `Groundfall.Control.Reloader` refreshes after every change here.
  """

  use Ash.Domain, otp_app: :groundfall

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
