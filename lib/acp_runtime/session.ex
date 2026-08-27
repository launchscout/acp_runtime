defmodule ACPRuntime.Session do
  @moduledoc "Owns one ACP agent process, protocol client, and normalized runtime state."

  use GenServer

  alias ACPRuntime.{Client, Notifier}

  @first_activity_warning_ms 15_000
  @stalled_prompt_warning_ms 60_000

  def child_spec(opts) do
    super(opts)
    |> Map.put(:restart, :temporary)
  end

  def start_link(opts) do
    session = Keyword.fetch!(opts, :session)
    registry = Keyword.fetch!(opts, :registry)
    GenServer.start_link(__MODULE__, opts, name: {:via, Registry, {registry, session.id}})
  end

  def ensure_started(context, session, opts \\ []) when is_map(session) do
    with nil <- whereis(session.id, Keyword.fetch!(opts, :registry)),
         {:ok, pid} <-
           DynamicSupervisor.start_child(
             Keyword.fetch!(opts, :session_supervisor),
             {__MODULE__, Keyword.merge(opts, context: context, session: session)}
           ) do
      {:ok, pid}
    else
      pid when is_pid(pid) -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end

  def whereis(session_id, registry) do
    case Registry.lookup(registry, session_id) do
      [{pid, _value}] -> pid
      [] -> nil
    end
  end

  def session_state(pid), do: GenServer.call(pid, :session_state)
  def state(pid), do: session_state(pid)
  def prompt(pid, prompt), do: GenServer.call(pid, {:prompt, prompt})
  def cancel(pid), do: GenServer.call(pid, :cancel)

  def request_permission(pid, tool_call, options) do
    GenServer.call(pid, {:request_permission, tool_call, options}, :infinity)
  end

  def resolve_permission(pid, request_id, option_id) do
    GenServer.call(pid, {:resolve_permission, request_id, option_id})
  end

  def terminate_session(pid), do: GenServer.call(pid, :terminate_session)
  def stop(pid), do: terminate_session(pid)

  @impl true
  def init(opts) do
    session = Keyword.fetch!(opts, :session)

    state = %{
      context: Keyword.fetch!(opts, :context),
      session: session,
      environment: session.environment,
      agent: session.agent,
      client_module: Keyword.get(opts, :client_module, Client),
      process_runner: Keyword.fetch!(opts, :process_runner),
      credential_provider: Keyword.fetch!(opts, :credential_provider),
      working_directory: Keyword.fetch!(opts, :working_directory),
      persistence: Keyword.fetch!(opts, :persistence),
      notifier: Keyword.fetch!(opts, :notifier),
      task_supervisor: Keyword.fetch!(opts, :task_supervisor),
      client_options: Keyword.get(opts, :client_options, []),
      process: nil,
      client: nil,
      remote_session_id: session.remote_session_id,
      acp_session_id: session.acp_session_id,
      status: String.to_existing_atom(session.status),
      error: session.last_error,
      pending_permissions: %{},
      next_permission_id: 1,
      next_event_id: 1,
      events: %{},
      event_order: [],
      message_events: %{},
      tool_events: %{},
      plan_event_id: nil,
      active_prompt_id: nil,
      agent_info: nil,
      agent_capabilities: %{},
      usage: nil,
      connect_task_ref: nil,
      prompt_started_monotonic: nil,
      prompt_warning: nil,
      diagnostics: %{
        phase: :connecting,
        started_at: timestamp(),
        transport_connected_at: nil,
        initialized_at: nil,
        session_created_at: nil,
        prompt_sent_at: nil,
        first_activity_at: nil,
        prompt_completed_at: nil,
        last_update_type: nil,
        protocol_error_count: 0,
        last_protocol_error: nil
      }
    }

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state) do
    owner = self()

    task =
      Task.Supervisor.async_nolink(state.task_supervisor, fn ->
        connect(state, owner)
      end)

    {:noreply, %{state | connect_task_ref: task.ref}}
  end

  @impl true
  def handle_call(:session_state, _from, state), do: {:reply, build_session_state(state), state}

  def handle_call({:prompt, prompt}, _from, %{status: :ready} = state)
      when is_binary(prompt) do
    case String.trim(prompt) do
      "" -> {:reply, {:error, :empty_prompt}, state}
      prompt -> start_prompt(state, prompt)
    end
  end

  def handle_call({:prompt, _prompt}, _from, state) do
    {:reply, {:error, {:not_ready, state.status}}, state}
  end

  def handle_call(:cancel, _from, %{status: :prompting} = state) do
    state.client_module.cancel(state.client, state.acp_session_id)

    state =
      state
      |> cancel_permissions()
      |> clear_prompt_warning(:cancelling)

    {:reply, :ok, state}
  end

  def handle_call(:cancel, _from, state), do: {:reply, {:error, :not_prompting}, state}

  def handle_call({:request_permission, tool_call, options}, from, state) do
    state = mark_prompt_activity(state, "permission_request")
    request_id = state.next_permission_id
    tool_call = permission_tool_call(state, tool_call)

    {state, event} =
      put_event(state, %{
        type: :permission,
        request_id: request_id,
        tool_call: tool_call,
        options: options || [],
        status: :pending
      })

    pending = %{event_id: event.id, options: options || [], from: from}

    state = %{
      state
      | next_permission_id: request_id + 1,
        pending_permissions: Map.put(state.pending_permissions, request_id, pending)
    }

    {:noreply, state}
  end

  def handle_call({:resolve_permission, request_id, option_id}, _from, state) do
    with {:ok, %{event_id: event_id, options: options, from: permission_from}} <-
           Map.fetch(state.pending_permissions, request_id),
         true <- Enum.any?(options, &(&1["optionId"] == option_id)) do
      GenServer.reply(permission_from, {:ok, %{"outcome" => "selected", "optionId" => option_id}})

      state =
        update_event(state, event_id, fn event ->
          Map.merge(event, %{status: :resolved, selected: option_id})
        end)

      {:reply, :ok,
       %{state | pending_permissions: Map.delete(state.pending_permissions, request_id)}}
    else
      false -> {:reply, {:error, :invalid_option}, state}
      :error -> {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call(:terminate_session, _from, state) do
    state = cancel_permissions(state)
    state.client_module.stop(state.client, state.status)
    kill_remote_session(state)

    state =
      %{state | client: nil, remote_session_id: nil, status: :stopped}
      |> persist_status()

    {:stop, :normal, :ok, state}
  end

  @impl true
  def handle_info({:acp_transport_connected, process, client}, state) do
    state = %{
      state
      | process: process,
        client: client,
        status: :initializing,
        diagnostics:
          Map.merge(state.diagnostics, %{
            phase: :initializing,
            transport_connected_at: timestamp()
          })
    }

    state = persist_status(state)
    broadcast_status(state)
    {:noreply, state}
  end

  def handle_info({:acp_transport_session_id, session_id}, state) when is_binary(session_id) do
    state = %{state | remote_session_id: session_id} |> persist_status()
    broadcast_status(state)
    {:noreply, state}
  end

  def handle_info({:acp_client_initialized, client, agent_info, agent_capabilities}, state) do
    state = %{
      state
      | client: client,
        status: :creating_session,
        agent_info: agent_info,
        agent_capabilities: agent_capabilities || %{},
        diagnostics:
          Map.merge(state.diagnostics, %{
            phase: :creating_session,
            initialized_at: timestamp()
          })
    }

    state = persist_status(state)
    broadcast_status(state)
    {:noreply, state}
  end

  def handle_info(
        {ref, {:ok, client, session_id, agent_info, agent_capabilities}},
        %{connect_task_ref: ref} = state
      ) do
    state = clear_connect_task(state)

    state = %{
      state
      | client: client,
        acp_session_id: session_id,
        agent_info: agent_info,
        agent_capabilities: agent_capabilities || %{},
        status: :ready,
        error: nil,
        diagnostics:
          Map.merge(state.diagnostics, %{
            phase: :ready,
            session_created_at: timestamp()
          })
    }

    state = persist_status(state)
    broadcast_status(state)
    {:noreply, state}
  end

  def handle_info({ref, {:error, reason}}, %{connect_task_ref: ref} = state) do
    state = clear_connect_task(state)
    state.client_module.stop(state.client, state.status)
    {:noreply, fail(%{state | client: nil}, connection_error(reason))}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{connect_task_ref: ref} = state) do
    state.client_module.stop(state.client, state.status)
    state = %{state | client: nil, connect_task_ref: nil}
    {:noreply, fail(state, connection_error({:connection_exception, reason}))}
  end

  def handle_info(
        {:prompt_result, prompt_id, {:ok, result}},
        %{active_prompt_id: prompt_id} = state
      )
      when is_map(result) do
    state =
      state
      |> finish_prompt()
      |> Map.put(:message_events, %{})
      |> Map.put(:error, nil)

    {state, _event} =
      put_event(state, %{type: :turn, stop_reason: result["stopReason"] || "unknown"})

    broadcast_status(state)
    {:noreply, state}
  end

  def handle_info(
        {:prompt_result, prompt_id, {:ok, _result}},
        %{active_prompt_id: prompt_id} = state
      ) do
    state = finish_prompt(state)
    {:noreply, record_error(state, "ACP prompt returned an invalid response.", :ready)}
  end

  def handle_info(
        {:prompt_result, prompt_id, {:error, reason}},
        %{active_prompt_id: prompt_id} = state
      ) do
    state = finish_prompt(state)
    {:noreply, record_error(state, "ACP prompt failed: #{format_error(reason)}", :ready)}
  end

  def handle_info({:prompt_result, _prompt_id, _result}, state), do: {:noreply, state}

  def handle_info({:acp_session_update, session_id, update}, state) do
    if session_id == state.acp_session_id do
      state = record_session_update(state, update)
      {:noreply, handle_session_update(state, update)}
    else
      {:noreply, state}
    end
  end

  def handle_info({:prompt_watchdog, prompt_id, level}, %{active_prompt_id: prompt_id} = state)
      when level in [:waiting, :stalled] do
    if state.diagnostics.first_activity_at,
      do: {:noreply, state},
      else: {:noreply, warn_prompt_stalled(state, level)}
  end

  def handle_info({:prompt_watchdog, _prompt_id, _level}, state), do: {:noreply, state}

  def handle_info({:acp_transport_log, data}, state) do
    {state, _event} = put_event(state, %{type: :log, text: data})
    {:noreply, state}
  end

  def handle_info({:acp_transport_protocol_error, reason}, state) do
    {:noreply, record_protocol_error(state, reason)}
  end

  def handle_info({:acp_transport_exit, code}, state) do
    state.client_module.stop(state.client, state.status)
    {:noreply, fail(%{state | client: nil}, "ACP agent exited with status #{code}.")}
  end

  def handle_info({:acp_transport_error, reason}, state) do
    state.client_module.stop(state.client, state.status)
    {:noreply, fail(%{state | client: nil}, "ACP transport error: #{inspect(reason)}")}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    state.client_module.stop(state.client, state.status)
    kill_remote_session(state)
    :ok
  end

  defp connect(state, owner) do
    with {:ok, environment} <-
           state.credential_provider.credential_env(state.context, state.agent) do
      # A persisted `acp_session_id` means this session already ran: the local
      # runtime died and is being restarted from its row. Hand the id down so
      # the client reclaims that conversation instead of opening a new one.
      opts = Keyword.put(state.client_options, :resume_session_id, state.acp_session_id)

      state.client_module.start_session(
        state.context,
        state.environment,
        owner,
        state.agent,
        state.working_directory,
        environment,
        opts
      )
    end
  end

  defp start_prompt(state, prompt) do
    {state, _event} = put_event(state, %{type: :user, text: prompt})
    prompt_id = make_ref()
    owner = self()

    case Task.Supervisor.start_child(state.task_supervisor, fn ->
           result = state.client_module.prompt(state.client, state.acp_session_id, prompt)
           send(owner, {:prompt_result, prompt_id, result})
         end) do
      {:ok, _pid} ->
        Process.send_after(
          self(),
          {:prompt_watchdog, prompt_id, :waiting},
          @first_activity_warning_ms
        )

        Process.send_after(
          self(),
          {:prompt_watchdog, prompt_id, :stalled},
          @stalled_prompt_warning_ms
        )

        state =
          %{
            state
            | status: :prompting,
              active_prompt_id: prompt_id,
              error: nil,
              prompt_started_monotonic: System.monotonic_time(:millisecond),
              prompt_warning: nil,
              diagnostics:
                Map.merge(state.diagnostics, %{
                  phase: :waiting_for_agent,
                  prompt_sent_at: timestamp(),
                  first_activity_at: nil,
                  prompt_completed_at: nil,
                  last_update_type: nil
                })
          }
          |> persist_status()

        broadcast_status(state)
        {:reply, :ok, state}

      {:error, reason} ->
        state = record_error(state, "Could not start the ACP prompt: #{inspect(reason)}", :ready)
        {:reply, {:error, reason}, state}
    end
  end

  defp handle_session_update(
         state,
         %{"sessionUpdate" => type, "content" => %{"type" => "text"} = content} = update
       )
       when type in ["agent_message_chunk", "agent_thought_chunk"] do
    role = message_role(type)
    key = {role, update["messageId"] || :current}
    append_message_chunk(state, key, role, content["text"] || "")
  end

  defp handle_session_update(state, %{"sessionUpdate" => "plan"} = update) do
    event = %{type: :plan, entries: update["entries"] || []}

    if state.plan_event_id do
      update_event(state, state.plan_event_id, &Map.merge(&1, event))
    else
      {state, event} = put_event(state, event)
      %{state | plan_event_id: event.id}
    end
  end

  defp handle_session_update(state, %{"sessionUpdate" => "tool_call"} = update) do
    tool_call_id = update["toolCallId"]
    {state, event} = put_event(state, Map.put(update, :type, :tool))
    %{state | tool_events: Map.put(state.tool_events, tool_call_id, event.id)}
  end

  defp handle_session_update(state, %{"sessionUpdate" => "tool_call_update"} = update) do
    case Map.fetch(state.tool_events, update["toolCallId"]) do
      {:ok, event_id} -> update_event(state, event_id, &Map.merge(&1, update))
      :error -> handle_session_update(state, Map.put(update, "sessionUpdate", "tool_call"))
    end
  end

  defp handle_session_update(state, %{"sessionUpdate" => "usage_update"} = update) do
    state = %{state | usage: update}
    broadcast_status(state)
    state
  end

  defp handle_session_update(state, %{"sessionUpdate" => "session_info_update"} = update) do
    agent_info = Map.merge(state.agent_info || %{}, Map.take(update, ["title"]))
    state = %{state | agent_info: agent_info}
    broadcast_status(state)
    state
  end

  defp handle_session_update(state, _update), do: state

  defp record_session_update(state, update) do
    update_type = update["sessionUpdate"] || "unknown"
    state = put_in(state.diagnostics.last_update_type, update_type)

    if prompt_activity_update?(update_type),
      do: mark_prompt_activity(state, update_type),
      else: state
  end

  defp prompt_activity_update?(type) do
    type not in [
      "unknown",
      "available_commands_update",
      "config_option_update",
      "current_mode_update",
      "session_info_update",
      "usage_update"
    ]
  end

  defp mark_prompt_activity(%{status: :prompting} = state, update_type) do
    state = put_in(state.diagnostics.last_update_type, update_type)

    if state.diagnostics.first_activity_at do
      state
    else
      state = %{
        state
        | prompt_warning: nil,
          diagnostics:
            Map.merge(state.diagnostics, %{phase: :agent_active, first_activity_at: timestamp()})
      }

      broadcast_status(state)
      state
    end
  end

  defp mark_prompt_activity(state, _update_type), do: state

  defp warn_prompt_stalled(state, level) do
    elapsed_seconds = prompt_elapsed_seconds(state)

    message =
      case level do
        :waiting ->
          "ACP is connected, but the agent has not produced prompt activity for #{elapsed_seconds} seconds."

        :stalled ->
          "The agent still has not produced prompt activity after #{elapsed_seconds} seconds. The prompt remains pending and has not been cancelled."
      end

    state = %{
      state
      | prompt_warning: %{level: level, elapsed_seconds: elapsed_seconds, message: message},
        diagnostics: Map.put(state.diagnostics, :phase, :waiting_for_first_activity)
    }

    broadcast_status(state)
    state
  end

  defp prompt_elapsed_seconds(%{prompt_started_monotonic: nil}), do: 0

  defp prompt_elapsed_seconds(state) do
    elapsed = System.monotonic_time(:millisecond) - state.prompt_started_monotonic
    max(div(elapsed, 1_000), 0)
  end

  defp clear_prompt_warning(state, phase) do
    state = %{state | prompt_warning: nil, diagnostics: Map.put(state.diagnostics, :phase, phase)}
    broadcast_status(state)
    state
  end

  defp finish_prompt(state) do
    %{
      state
      | active_prompt_id: nil,
        status: :ready,
        prompt_started_monotonic: nil,
        prompt_warning: nil,
        diagnostics:
          Map.merge(state.diagnostics, %{phase: :ready, prompt_completed_at: timestamp()})
    }
    |> persist_status()
  end

  defp append_message_chunk(state, key, role, text) do
    case Map.fetch(state.message_events, key) do
      {:ok, event_id} ->
        update_event(state, event_id, &Map.update!(&1, :text, fn current -> current <> text end))

      :error ->
        {state, event} = put_event(state, %{type: role, text: text})
        %{state | message_events: Map.put(state.message_events, key, event.id)}
    end
  end

  defp permission_tool_call(state, tool_call) when is_map(tool_call) do
    with tool_call_id when is_binary(tool_call_id) <- tool_call["toolCallId"],
         {:ok, event_id} <- Map.fetch(state.tool_events, tool_call_id),
         {:ok, tool_event} <- Map.fetch(state.events, event_id) do
      tool_event
      |> Map.drop([:id, :type])
      |> Map.merge(tool_call)
    else
      _other -> tool_call
    end
  end

  defp permission_tool_call(_state, _tool_call), do: %{}

  defp cancel_permissions(state) do
    Enum.reduce(state.pending_permissions, %{state | pending_permissions: %{}}, fn
      {_request_id, %{event_id: event_id, from: from}}, acc ->
        GenServer.reply(from, {:ok, %{"outcome" => "cancelled"}})
        update_event(acc, event_id, &Map.merge(&1, %{status: :cancelled}))
    end)
  end

  defp put_event(state, attrs) do
    id = "acp-event-#{state.next_event_id}"
    event = Map.put(attrs, :id, id)

    state = %{
      state
      | next_event_id: state.next_event_id + 1,
        events: Map.put(state.events, id, event),
        event_order: [id | state.event_order]
    }

    broadcast_event(state, event)
    {state, event}
  end

  defp update_event(state, event_id, update) do
    case Map.fetch(state.events, event_id) do
      {:ok, event} ->
        event = update.(event)
        state = %{state | events: Map.put(state.events, event_id, event)}
        broadcast_event(state, event)
        state

      :error ->
        state
    end
  end

  defp record_protocol_error(state, reason) do
    message = format_protocol_error(reason)

    state = %{
      state
      | diagnostics:
          Map.merge(state.diagnostics, %{
            protocol_error_count: state.diagnostics.protocol_error_count + 1,
            last_protocol_error: message
          })
    }

    {state, _event} = put_event(state, %{type: :error, text: message})
    broadcast_status(state)
    state
  end

  defp fail(state, message), do: state |> cancel_permissions() |> record_error(message, :error)

  defp record_error(state, message, status) do
    state = %{
      state
      | status: status,
        error: message,
        prompt_warning: nil,
        diagnostics: Map.put(state.diagnostics, :phase, status)
    }

    state = persist_status(state)
    {state, _event} = put_event(state, %{type: :error, text: message})
    broadcast_status(state)
    state
  end

  defp build_session_state(state) do
    %{
      status: state.status,
      session_id: state.session.id,
      error: state.error,
      acp_session_id: state.acp_session_id,
      remote_session_id: state.remote_session_id,
      agent_info: state.agent_info,
      agent_capabilities: state.agent_capabilities,
      usage: state.usage,
      prompt_warning: state.prompt_warning,
      diagnostics: state.diagnostics,
      events: Enum.map(Enum.reverse(state.event_order), &Map.fetch!(state.events, &1))
    }
  end

  defp broadcast_event(state, event) do
    Notifier.notify(state.notifier, state.session.id, {:acp_event, event})
  end

  defp broadcast_status(state) do
    session_state = Map.delete(build_session_state(state), :events)

    Notifier.notify(state.notifier, state.session.id, {:acp_status, session_state})
  end

  defp kill_remote_session(%{remote_session_id: nil}), do: :ok

  defp kill_remote_session(state) do
    state.process_runner.kill_process(
      state.context,
      state.environment.id,
      state.remote_session_id
    )
  end

  defp connection_error({:invalid_agent_config, message}),
    do: "The ACP agent configuration is invalid: #{message}"

  defp connection_error({:new_session_failed, reason}),
    do: "ACP session/new failed: #{format_error(reason)}"

  defp connection_error(:missing_session_id), do: "ACP session/new returned no sessionId."
  defp connection_error(:not_found), do: "The required personal credential is not configured."

  defp connection_error(:shell_startup_timeout),
    do: "The environment shell did not finish starting before the timeout."

  defp connection_error({:shell_startup_output_too_large, bytes}),
    do: "The environment shell produced too much startup output (#{bytes} bytes)."

  defp connection_error({:shell_startup_exit, code}),
    do: "The environment shell exited with status #{code} before starting the ACP agent."

  defp connection_error({:shell_startup_transport_error, reason}),
    do: "The environment shell failed before starting the ACP agent: #{inspect(reason)}"

  defp connection_error(reason), do: "Could not start the ACP agent: #{inspect(reason)}"

  defp message_role("agent_message_chunk"), do: :agent
  defp message_role("agent_thought_chunk"), do: :thought

  defp format_error(%{"message" => message}) when is_binary(message), do: message
  defp format_error(reason), do: inspect(reason)

  defp format_protocol_error({:invalid_json, %Jason.DecodeError{data: data}})
       when is_binary(data) do
    "Non-ACP output was received on stdout:\n\n#{truncate_output(data)}\n\nACP requires stdout to contain one JSON message per line."
  end

  defp format_protocol_error({:invalid_message, data}) when is_binary(data),
    do: "A non-object ACP message was received on stdout:\n\n#{truncate_output(data)}"

  defp format_protocol_error({:message_too_large, bytes}),
    do: "An ACP stdout message exceeded the 2 MB limit (#{bytes} bytes)."

  defp format_protocol_error(reason), do: "Invalid ACP output: #{inspect(reason)}"

  defp truncate_output(data) when byte_size(data) <= 2_000, do: data
  defp truncate_output(data), do: binary_part(data, 0, 2_000) <> "…"

  defp timestamp do
    DateTime.utc_now()
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp clear_connect_task(%{connect_task_ref: nil} = state), do: state

  defp clear_connect_task(%{connect_task_ref: ref} = state) do
    Process.demonitor(ref, [:flush])
    %{state | connect_task_ref: nil}
  end

  defp persist_status(state) do
    attrs = %{
      status: Atom.to_string(state.status),
      remote_session_id: state.remote_session_id,
      acp_session_id: state.acp_session_id,
      last_error: state.error,
      ended_at: if(state.status == :stopped, do: DateTime.utc_now(:second))
    }

    case state.persistence.update(state.session, attrs) do
      {:ok, session} -> %{state | session: session}
      {:error, _reason} -> state
    end
  end
end
