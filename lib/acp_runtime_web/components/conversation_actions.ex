defmodule ACPRuntimeWeb.ConversationActions do
  @moduledoc "Action contract used by the reusable ACP conversation component."

  @callback prompt(context :: term(), prompt :: String.t()) :: :ok | {:error, term()}
  @callback cancel(context :: term()) :: :ok | {:error, term()}
  @callback resolve_permission(
              context :: term(),
              request_id :: integer(),
              option_id :: String.t()
            ) ::
              :ok | {:error, term()}
  @callback terminate(context :: term()) :: :ok | {:error, term()}
end
