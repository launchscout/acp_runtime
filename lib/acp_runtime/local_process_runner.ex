defmodule ACPRuntime.LocalProcessRunner do
  @moduledoc "Runs ACP agent commands as local OS processes."

  @behaviour ACPRuntime.ProcessRunner

  alias ACPRuntime.LocalProcess

  @impl true
  def start_process(_context, _target_id, command, opts) do
    session_id = local_session_id()

    child_opts = [
      session_id: session_id,
      owner: Keyword.fetch!(opts, :owner),
      command: command,
      working_directory: Keyword.fetch!(opts, :working_directory),
      environment: Keyword.get(opts, :environment, %{})
    ]

    with {:ok, pid} <-
           DynamicSupervisor.start_child(
             ACPRuntime.LocalProcessSupervisor,
             {LocalProcess, child_opts}
           ) do
      {:ok, LocalProcess.process(pid)}
    end
  end

  @impl true
  def process_write(pid, data) when is_pid(pid), do: LocalProcess.write(pid, data)
  def process_write(_pid, _data), do: {:error, :invalid_process}

  @impl true
  def kill_process(_context, _target_id, session_id) when is_binary(session_id) do
    case Registry.lookup(ACPRuntime.LocalProcessRegistry, session_id) do
      [{pid, _value}] -> stop_process(pid)
      [] -> :ok
    end
  end

  def kill_process(_context, _target_id, _session_id), do: {:error, :invalid_session_id}

  defp local_session_id do
    "local-" <> (:crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false))
  end

  defp stop_process(pid) do
    LocalProcess.stop(pid)
  catch
    :exit, _reason -> :ok
  end
end
