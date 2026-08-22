defmodule ACPRuntime.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @source_url "https://github.com/launchscout/acp_runtime"

  def project do
    [
      app: :acp_runtime,
      version: @version,
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: "Supervised Agent Client Protocol sessions over pluggable process runners",
      source_url: @source_url,
      homepage_url: @source_url,
      docs: [main: "readme", extras: ["README.md"]],
      aliases: aliases()
    ]
  end

  def application do
    [mod: {ACPRuntime.Application, []}, extra_applications: [:logger, :runtime_tools]]
  end

  def cli do
    [preferred_envs: [precommit: :test]]
  end

  defp deps do
    [
      {:ex_mcp, "~> 0.12.0"},
      {:earmark_parser, "~> 1.4"},
      {:jason, "~> 1.4"},
      {:phoenix, "~> 1.8.3"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_view, "~> 1.1"},
      {:bandit, "~> 1.5"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp aliases do
    [
      setup: ["deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["esbuild.install --if-missing"],
      "assets.build": ["esbuild acp_runtime"],
      precommit: ["format --check-formatted", "compile --warnings-as-errors", "test"]
    ]
  end
end
