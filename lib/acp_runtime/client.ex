defmodule ACPRuntime.Client do
  @moduledoc "Starts and controls the underlying ExMCP ACP client."

  alias ExMCP.ACP.Client, as: ExMCPClient
  alias ACPRuntime.{Handler, ProcessTransport}

  @new_session_timeout 15_000

  def start_session(context, target, owner, agent, cwd, env, opts \\ [])

  def start_session(context, target, owner, agent, cwd, env, opts)
      when is_map(target) and is_pid(owner) and is_map(agent) and is_binary(cwd) and is_map(env) do
    with {:ok, client} <- start_client(context, target, cwd, owner, agent, env, opts) do
      {agent_info, agent_capabilities} = metadata(client)
      send(owner, {:acp_client_initialized, client, agent_info, agent_capabilities})
      open_session(client, cwd, agent_info, agent_capabilities, opts[:resume_session_id])
    end
  end

  def prompt(client, session_id, prompt) do
    ExMCPClient.prompt(client, session_id, prompt, timeout: :infinity)
  catch
    :exit, reason -> {:error, {:client_exit, reason}}
  end

  def cancel(client, session_id), do: ExMCPClient.cancel(client, session_id)

  def stop(nil, _status), do: :ok

  def stop(client, status) when status in [:connecting, :initializing] do
    if Process.alive?(client), do: Process.exit(client, :kill)
    :ok
  end

  def stop(client, _status) do
    GenServer.stop(client, :normal)
    :ok
  catch
    :exit, {:noproc, _call} -> :ok
    :exit, {:normal, _call} -> :ok
  end

  defp start_client(context, target, cwd, owner, agent, env, client_opts) do
    supervisor = Keyword.fetch!(client_opts, :supervisor)
    process_runner = Keyword.fetch!(client_opts, :process_runner)

    transport_opts =
      Keyword.take(client_opts, [
        :shell_startup_timeout,
        :process_session_id,
        :process_name,
        :process_metadata
      ])

    opts =
      [
        transport_mod: ProcessTransport,
        scope: context,
        environment_id: target.id,
        session_owner: owner,
        executable: agent.executable,
        args: agent.args || [],
        cwd: cwd,
        environment: env,
        process_runner: process_runner,
        handler: Handler,
        handler_opts: [session: owner],
        event_listener: owner,
        client_info: Keyword.get(client_opts, :client_info, default_client_info()),
        capabilities: Keyword.get(client_opts, :capabilities, %{})
      ] ++ transport_opts

    child_spec = %{
      id: make_ref(),
      start: {ExMCPClient, :start_link, [opts]},
      restart: :temporary
    }

    DynamicSupervisor.start_child(supervisor, child_spec)
  end

  # A session that already carries an ACP session id is being resumed rather
  # than started: the agent still holds that conversation, so `session/load`
  # restores it (replaying the history as `session/update` notifications)
  # instead of handing the user a fresh, empty transcript for work that is
  # still there.
  #
  # The load is best-effort. An agent that doesn't advertise `loadSession`, or
  # one that has since expired the session, must still leave the user with a
  # working agent — so those fall back to opening a new session rather than
  # failing the connect outright.
  defp open_session(client, cwd, agent_info, agent_capabilities, resume_session_id)
       when is_binary(resume_session_id) and resume_session_id != "" do
    case ExMCPClient.load_session(client, resume_session_id, cwd, timeout: @new_session_timeout) do
      {:ok, _result} ->
        {:ok, client, resume_session_id, agent_info, agent_capabilities}

      {:error, _reason} ->
        open_session(client, cwd, agent_info, agent_capabilities, nil)
    end
  end

  defp open_session(client, cwd, agent_info, agent_capabilities, _resume_session_id) do
    case ExMCPClient.new_session(client, cwd, timeout: @new_session_timeout) do
      {:ok, %{"sessionId" => session_id}} when is_binary(session_id) ->
        {:ok, client, session_id, agent_info, agent_capabilities}

      {:ok, _result} ->
        stop(client, :ready)
        {:error, :missing_session_id}

      {:error, reason} ->
        stop(client, :ready)
        {:error, {:new_session_failed, reason}}
    end
  end

  defp metadata(client) do
    case :sys.get_state(client) do
      %ExMCPClient{agent_info: agent_info, agent_capabilities: agent_capabilities} ->
        {agent_info, agent_capabilities || %{}}

      _state ->
        {nil, %{}}
    end
  end

  defp default_client_info do
    %{
      "name" => "acp_runtime",
      "title" => "ACP Runtime",
      "version" => Application.spec(:acp_runtime, :vsn) |> to_string()
    }
  end
end
