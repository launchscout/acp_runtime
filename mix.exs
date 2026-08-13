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
    [extra_applications: [:logger]]
  end

  def cli do
    [preferred_envs: [precommit: :test]]
  end

  defp deps do
    [
      {:ex_mcp, "~> 0.12.0"},
      {:jason, "~> 1.4"},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp aliases do
    [
      precommit: ["format --check-formatted", "compile --warnings-as-errors", "test"]
    ]
  end
end
