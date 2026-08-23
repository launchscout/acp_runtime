import Config

if config_env() == :prod do
  config :acp_runtime, ACPRuntimeWeb.Endpoint,
    http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT") || "4000")],
    secret_key_base:
      System.get_env("SECRET_KEY_BASE") ||
        raise("SECRET_KEY_BASE must be set when running the ACP Runtime web UI in production")
end
