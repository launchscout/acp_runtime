defmodule ACPRuntimeWeb.SessionActions do
  @moduledoc false

  @behaviour ACPRuntimeWeb.ConversationActions

  @impl true
  def prompt(session, prompt), do: ACPRuntime.prompt(session, prompt)

  @impl true
  def cancel(session), do: ACPRuntime.cancel(session)

  @impl true
  def resolve_permission(session, request_id, option_id) do
    ACPRuntime.resolve_permission(session, request_id, option_id)
  end

  @impl true
  def terminate(session), do: ACPRuntime.stop(session)
end
