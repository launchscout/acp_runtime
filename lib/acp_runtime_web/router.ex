defmodule ACPRuntimeWeb.Router do
  use ACPRuntimeWeb, :router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:put_root_layout, html: {ACPRuntimeWeb.Layouts, :root})
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
  end

  scope "/", ACPRuntimeWeb do
    pipe_through(:browser)

    live("/", LocalAgentLive, :index)
  end
end
