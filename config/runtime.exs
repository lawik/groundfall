import Config

if config_env() == :prod do
  config :groundfall, Groundfall.Repo, pool_size: 5
end
