import Config

config :logger, level: :warning

config :groundfall,
  home: Path.expand("../tmp/test#{System.get_env("MIX_TEST_PARTITION")}", __DIR__),
  service: false

config :groundfall, Groundfall.Repo, pool_size: 5
