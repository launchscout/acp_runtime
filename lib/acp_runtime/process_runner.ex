defmodule ACPRuntime.ProcessRunner do
  @moduledoc """
  Contract for running an ACP agent in a host-managed execution environment.

  The runner must forward process messages to the requested owner using the
  forms `{:stdout, process, data}`, `{:stderr, process, data}`,
  `{:exit, process, code}`, and `{:error, process, reason}`.
  """

  @type process :: %{
          required(:pid) => pid(),
          required(:session_id) => String.t(),
          optional(atom()) => term()
        }

  @callback start_process(
              context :: term(),
              target_id :: term(),
              command :: [String.t()],
              keyword()
            ) ::
              {:ok, process()} | {:error, term()}
  @callback process_write(pid(), iodata()) :: :ok | {:error, term()}
  @callback kill_process(context :: term(), target_id :: term(), process_id :: String.t()) ::
              :ok | {:error, term()}
end
