import Config

if config_env() == :prod do
  config :ash,
    keyset_signing_secret:
      System.get_env("ASH_KEYSET_SIGNING_SECRET") ||
        raise("environment variable ASH_KEYSET_SIGNING_SECRET is missing")

  config :groundfall, Groundfall.Repo,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")
end
