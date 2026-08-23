defmodule ACPRuntime.PubSubNotifier do
  @moduledoc false

  @behaviour ACPRuntime.Notifier

  @impl true
  def broadcast(opts, session_id, message) do
    pubsub = Keyword.fetch!(opts, :pubsub)
    Phoenix.PubSub.broadcast(pubsub, topic(session_id), message)
  end

  def topic(session_id), do: "acp_runtime_sessions:#{session_id}"
end
