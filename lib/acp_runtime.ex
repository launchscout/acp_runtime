defmodule ACPRuntime do
  @moduledoc """
  Supervised Agent Client Protocol sessions over pluggable process runners.

  `ACPRuntime.Session` owns the agent process and protocol client, aggregates
  normalized events, and exposes the prompt and permission lifecycle.
  """

  alias ACPRuntime.Session

  defdelegate state(server), to: Session
  defdelegate prompt(server, prompt), to: Session
  defdelegate cancel(server), to: Session
  defdelegate resolve_permission(server, request_id, option_id), to: Session
  defdelegate stop(server), to: Session
end
