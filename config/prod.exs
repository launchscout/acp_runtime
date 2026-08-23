import Config

config :acp_runtime, ACPRuntimeWeb.Endpoint,
  cache_static_manifest: "priv/static/cache_manifest.json"

config :logger, level: :info
