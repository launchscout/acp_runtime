defmodule ACPRuntime.Handler do
  @moduledoc false

  @behaviour ExMCP.ACP.Client.Handler

  alias ACPRuntime.Session

  @impl true
  def init(opts), do: {:ok, %{session: Keyword.fetch!(opts, :session)}}

  @impl true
  def handle_session_update(_session_id, _update, state), do: {:ok, state}

  @impl true
  def handle_permission_request(_session_id, tool_call, options, state) do
    case Session.request_permission(state.session, tool_call, options) do
      {:ok, outcome} -> {:ok, outcome, state}
      {:error, reason} -> {:error, reason, state}
    end
  end
end
