defmodule ACPRuntimeWeb.Layouts do
  @moduledoc false

  use ACPRuntimeWeb, :html

  attr(:flash, :map, required: true)
  slot(:inner_block, required: true)

  def app(assigns) do
    ~H"""
    <main class="acp-page-shell">
      <div :if={message = Phoenix.Flash.get(@flash, :error)} class="acp-page-flash" role="alert">
        {message}
      </div>
      {render_slot(@inner_block)}
    </main>
    """
  end

  attr(:inner_content, :any, required: true)

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={get_csrf_token()} />
        <.live_title default="ACP Runtime">{assigns[:page_title]}</.live_title>
        <link phx-track-static rel="stylesheet" href={~p"/assets/acp_runtime.css"} />
        <script defer phx-track-static type="text/javascript" src={~p"/assets/app.js"}>
        </script>
      </head>
      <body class="acp-runtime-standalone">
        {@inner_content}
      </body>
    </html>
    """
  end
end
