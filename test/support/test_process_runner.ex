defmodule ACPRuntime.TestProcessRunner do
  @moduledoc false

  @behaviour ACPRuntime.ProcessRunner

  @impl true
  def start_process(context, target_id, command, opts) do
    test_pid = test_pid(context)
    ref = make_ref()
    process = %{pid: test_pid, ref: ref, session_id: "remote-session-1"}
    send(test_pid, {:acp_process_started, self(), target_id, command, opts, process})
    {:ok, process}
  end

  @impl true
  def process_write(test_pid, data) when is_pid(test_pid) do
    send(test_pid, {:acp_process_write, IO.iodata_to_binary(data)})
    :ok
  end

  @impl true
  def kill_process(context, target_id, session_id) do
    test_pid = test_pid(context)
    send(test_pid, {:acp_process_killed, target_id, session_id})
    :ok
  end

  defp test_pid(pid) when is_pid(pid), do: pid
end
