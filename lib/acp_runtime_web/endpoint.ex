defmodule ACPRuntimeWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :acp_runtime

  @session_options [
    store: :cookie,
    key: "_acp_runtime_key",
    signing_salt: "acpRuntimeSession",
    same_site: "Lax"
  ]

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false
  )

  plug(Plug.Static,
    at: "/",
    from: :acp_runtime,
    gzip: not code_reloading?,
    only: ACPRuntimeWeb.static_paths()
  )

  if code_reloading? do
    plug(Phoenix.CodeReloader)
  end

  plug(Plug.RequestId)
  plug(Plug.Telemetry, event_prefix: [:phoenix, :endpoint])

  plug(Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()
  )

  plug(Plug.MethodOverride)
  plug(Plug.Head)
  plug(Plug.Session, @session_options)
  plug(ACPRuntimeWeb.Router)
end
