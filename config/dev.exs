import Config

config :acp_runtime, web_enabled: true

config :acp_runtime, ACPRuntimeWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT") || "4000")],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "f7NzKjVVWQMVz8GmEsPBymEGFAPjHhxnmtvu7jseuPkxFNfMnLZSnzrXPWNCng5E",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:acp_runtime, ~w(--sourcemap=inline --watch)]}
  ]

config :phoenix, :plug_init_mode, :runtime
config :phoenix_live_view, debug_heex_annotations: true, enable_expensive_runtime_checks: true
