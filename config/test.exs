import Config

config :logger, level: :warning

config :groundfall, Groundfall.Repo,
  database: Path.join(__DIR__, "../path/to/your#{System.get_env("MIX_TEST_PARTITION")}.db"),
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10

config :ash,
  policies: [show_policy_breakdowns?: true],
  keyset_signing_secret: "RJjvw57ojS5d0Kb+OLR3p4XAFV+1tRRcHwVRMXtzzDE",
  disable_async?: true
