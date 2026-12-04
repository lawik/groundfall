import Config

# In development everything lives in the project, under tmp/.
config :groundfall, home: Path.expand("../tmp/groundfall", __DIR__)

config :groundfall, Groundfall.Repo,
  show_sensitive_data_on_connection_error: true,
  pool_size: 5

config :ash, policies: [show_policy_breakdowns?: true]
