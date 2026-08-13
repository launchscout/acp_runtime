defmodule ACPRuntime.Notifier do
  @moduledoc "Receives normalized runtime events and status snapshots."

  @callback broadcast(session_id :: term(), message :: term()) :: :ok | term()
  @callback broadcast(options :: term(), session_id :: term(), message :: term()) :: :ok | term()

  @optional_callbacks broadcast: 2, broadcast: 3

  def notify({module, options}, session_id, message) do
    module.broadcast(options, session_id, message)
  end

  def notify(module, session_id, message) when is_atom(module) do
    module.broadcast(session_id, message)
  end
end
