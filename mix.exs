defmodule Groundfall.MixProject do
  use Mix.Project

  def project() do
    [
      app: :groundfall,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      consolidate_protocols: Mix.env() != :dev,
      aliases: aliases(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      name: "Groundfall",
      description: "Agent sessions in small VMs whose network traffic all passes through a local proxy",
      source_url: "https://github.com/lawik/groundfall",
      elixirc_paths: elixirc_paths(Mix.env())
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application() do
    [
      extra_applications: [:logger, :crypto, :public_key, :ssl, :inets],
      mod: {Groundfall.Application, []}
    ]
  end

  def cli() do
    [preferred_envs: [precommit: :test]]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps() do
    [
      {:horizon, github: "lawik/horizon"},
      {:bandit, "~> 1.5"},
      {:plug, "~> 1.16"},
      {:finch, "~> 0.19"},
      {:x509, "~> 0.8"},
      {:jason, "~> 1.4"},
      {:phoenix, "~> 1.8.9"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons", tag: "v2.2.0", sparse: "optimized", app: false, compile: false, depth: 1},
      {:daisyui,
       github: "saadeghi/daisyui", tag: "v5.5.20", sparse: "packages/bundle", app: false, compile: false, depth: 1},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:sourceror, "~> 1.8", only: [:dev, :test]},
      {:ash_sqlite, "~> 0.3"},
      {:ash, "~> 3.0"},
      {:ash_json_api, "~> 1.0"},
      {:open_api_spex, "~> 3.0"},
      {:ash_ai, "~> 1.4"},
      {:igniter, "~> 0.6", only: [:dev, :test]}
    ]
  end

  defp aliases() do
    [
      setup: ["deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind groundfall --minify", "esbuild groundfall --minify"],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "credo --strict", "test"]
    ]
  end

  defp elixirc_paths(_env), do: ["lib"]
end
