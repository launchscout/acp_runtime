defmodule ACPRuntime.MemoryPersistence do
  @moduledoc false

  @behaviour ACPRuntime.Persistence

  @impl true
  def update(session, attrs) when is_map(session) and is_map(attrs) do
    {:ok, Map.merge(session, attrs)}
  end
end
