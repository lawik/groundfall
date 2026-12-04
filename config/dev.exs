import Config

config :groundfall, Groundfall.Repo,
  database: "../path/to/your.db",
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

config :ash,
  policies: [show_policy_breakdowns?: true],
  keyset_signing_secret: "n5ZQjRO39W1b5aelMU/OvwN6NEv1+Ae6xrkjRNmvz6g"
