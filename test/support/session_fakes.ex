defmodule ACPRuntime.ClientFake do
  @moduledoc false

  def start_session(context, target, owner, agent, cwd, env, _opts) do
    test_pid = test_pid(context)
    send(test_pid, {:acp_fake_client_started, target, owner, agent, cwd, env})
    send(owner, {:acp_transport_connected, %{ref: make_ref()}, test_pid})
    send(owner, {:acp_transport_session_id, "remote-session-1"})
    send(owner, {:acp_client_initialized, test_pid, %{"title" => "Fake Agent"}, %{}})
    {:ok, test_pid, "acp-session-1", %{"title" => "Fake Agent"}, %{}}
  end

  def prompt(test_pid, session_id, prompt) do
    send(test_pid, {:acp_fake_prompt, self(), session_id, prompt})

    receive do
      {:complete_acp_fake_prompt, result} -> result
    end
  end

  def cancel(test_pid, session_id) do
    send(test_pid, {:acp_fake_cancel, session_id})
    :ok
  end

  def stop(nil, _status), do: :ok

  def stop(test_pid, status) do
    send(test_pid, {:acp_fake_stop, status})
    :ok
  end

  defp test_pid(pid) when is_pid(pid), do: pid
end

defmodule ACPRuntime.CredentialFake do
  @moduledoc false

  def credential_env(context, agent) do
    send(context, {:acp_fake_credentials, agent.id})
    {:ok, %{"OPENAI_API_KEY" => "secret"}}
  end
end

defmodule ACPRuntime.WorkingDirectoryFake do
  @moduledoc false

  def resolve(context, target_id, opts) do
    send(context, {:acp_fake_working_directory, target_id, opts})
    {:ok, "/workspace/repository"}
  end
end

defmodule ACPRuntime.SessionPersistenceFake do
  @moduledoc false

  def update(session, attrs), do: {:ok, Map.merge(session, attrs)}
end

defmodule ACPRuntime.TestNotifier do
  @moduledoc false

  def broadcast(test_pid, _session_id, message) do
    send(test_pid, message)
    :ok
  end
end
