import Config

config :acp_runtime,
  web_enabled: false,
  agent_process: [
    executable: "opencode",
    args: ["acp"],
    working_directory: nil,
    environment: %{}
  ]

config :acp_runtime, ACPRuntimeWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [html: ACPRuntimeWeb.ErrorHTML], layout: false],
  pubsub_server: ACPRuntime.PubSub,
  live_view: [signing_salt: "acpRuntimeLiveView"]

config :esbuild,
  version: "0.25.4",
  acp_runtime: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :json_library, Jason

import_config "#{config_env()}.exs"
