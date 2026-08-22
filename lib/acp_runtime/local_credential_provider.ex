defmodule ACPRuntime.LocalCredentialProvider do
  @moduledoc false

  def credential_env(%{environment: environment}, _agent) when is_map(environment) do
    {:ok, environment}
  end
end
