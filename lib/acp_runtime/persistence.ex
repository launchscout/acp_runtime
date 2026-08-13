defmodule ACPRuntime.Persistence do
  @moduledoc "Persists runtime checkpoint fields into an application-owned session record."

  @callback update(session :: term(), attrs :: map()) :: {:ok, term()} | {:error, term()}
end
