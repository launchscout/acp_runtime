defmodule ACPRuntime.SessionTest do
  use ExUnit.Case, async: false

  alias ACPRuntime.{
    ClientFake,
    CredentialFake,
    Session,
    SessionPersistenceFake,
    TestNotifier,
    TestProcessRunner
  }

  test "runs prompts, aggregates updates, resolves permissions, and terminates remotely" do
    session = session_fixture()
    agent = session.agent
    agent_id = agent.id
    environment = session.environment
    environment_id = environment.id
    options = session_options(session)

    pid =
      start_supervised!({
        Session,
        options
      })

    assert Session.whereis(session.id, ACPRuntime.TestRegistry) == pid
    assert Session.whereis(unique_id(), ACPRuntime.TestRegistry) == nil
    assert {:ok, ^pid} = Session.ensure_started(self(), session, options)

    assert_receive {:acp_fake_credentials, ^agent_id}

    assert_receive {:acp_fake_client_started, ^environment, ^pid, ^agent, "/workspace/repository",
                    %{"OPENAI_API_KEY" => "secret"}}

    assert_receive {:acp_status,
                    %{
                      status: :ready,
                      acp_session_id: "acp-session-1",
                      remote_session_id: "remote-session-1"
                    }}

    assert %{status: :ready, session_id: session_id} = Session.session_state(pid)
    assert session_id == session.id

    assert :ok = Session.prompt(pid, "Fix the tests")
    assert_receive {:acp_fake_prompt, prompt_task, "acp-session-1", "Fix the tests"}
    assert_receive {:acp_event, %{type: :user, text: "Fix the tests"}}

    send(pid, {
      :acp_session_update,
      "acp-session-1",
      %{
        "sessionUpdate" => "agent_message_chunk",
        "messageId" => "message-1",
        "content" => %{"type" => "text", "text" => "Done"}
      }
    })

    assert_receive {:acp_event, %{type: :agent, text: "Done"}}

    send(pid, {
      :acp_session_update,
      "acp-session-1",
      %{
        "sessionUpdate" => "agent_thought_chunk",
        "messageId" => "thought-1",
        "content" => %{"type" => "text", "text" => "Checking"}
      }
    })

    send(pid, {
      :acp_session_update,
      "acp-session-1",
      %{
        "sessionUpdate" => "plan",
        "entries" => [%{"content" => "Run tests", "status" => "in_progress"}]
      }
    })

    send(pid, {
      :acp_session_update,
      "acp-session-1",
      %{
        "sessionUpdate" => "tool_call",
        "toolCallId" => "tool-1",
        "title" => "Run tests",
        "status" => "pending"
      }
    })

    send(pid, {
      :acp_session_update,
      "acp-session-1",
      %{
        "sessionUpdate" => "tool_call_update",
        "toolCallId" => "tool-1",
        "status" => "completed"
      }
    })

    send(pid, {
      :acp_session_update,
      "acp-session-1",
      %{"sessionUpdate" => "usage_update", "used" => 42}
    })

    send(pid, {
      :acp_session_update,
      "acp-session-1",
      %{"sessionUpdate" => "session_info_update", "title" => "Updated Agent"}
    })

    assert_receive {:acp_event, %{type: :thought, text: "Checking"}}
    assert_receive {:acp_event, %{type: :plan}}
    assert_receive {:acp_event, %{"status" => "pending", type: :tool}}
    assert_receive {:acp_event, %{"status" => "completed", type: :tool}}
    assert_receive {:acp_status, %{usage: %{"used" => 42}}}
    assert_receive {:acp_status, %{agent_info: %{"title" => "Updated Agent"}}}

    test_pid = self()

    permission_task =
      start_supervised!({
        Task,
        fn ->
          result =
            Session.request_permission(
              pid,
              %{"toolCallId" => "tool-1"},
              [%{"optionId" => "allow-once"}]
            )

          send(test_pid, {:permission_result, result})
        end
      })

    monitor = Process.monitor(permission_task)

    assert_receive {:acp_event,
                    %{
                      type: :permission,
                      request_id: request_id,
                      status: :pending
                    }}

    assert {:error, :invalid_option} =
             Session.resolve_permission(pid, request_id, "invalid")

    assert :ok = Session.resolve_permission(pid, request_id, "allow-once")
    assert {:error, :not_found} = Session.resolve_permission(pid, request_id, "allow-once")
    assert_receive {:permission_result, {:ok, %{"outcome" => "selected"}}}
    assert_receive {:DOWN, ^monitor, :process, ^permission_task, :normal}

    send(prompt_task, {:complete_acp_fake_prompt, {:ok, %{"stopReason" => "end_turn"}}})
    assert_receive {:acp_event, %{type: :turn, stop_reason: "end_turn"}}
    assert_receive {:acp_status, %{status: :ready}}

    assert :ok = Session.terminate_session(pid)
    assert_receive {:acp_fake_stop, :ready}
    assert_receive {:acp_process_killed, ^environment_id, "remote-session-1"}
  end

  test "resumes a persisted ACP session instead of starting a fresh one" do
    # A session whose local runtime died — crashed, or lost to a restart — is
    # restarted from its persisted row. The agent still holds the conversation,
    # so reconnecting has to reclaim it rather than hand the user an empty
    # transcript for work that is still there.
    session = %{session_fixture() | acp_session_id: "acp-session-earlier", status: "ready"}

    pid = start_supervised!({Session, session_options(session)})

    assert_receive {:acp_fake_client_options, opts}
    assert opts[:resume_session_id] == "acp-session-earlier"

    assert_receive {:acp_status, %{status: :ready, acp_session_id: "acp-session-earlier"}}
    assert %{status: :ready} = Session.session_state(pid)
  end

  test "starts a new ACP session when there is nothing to resume" do
    session = session_fixture()

    start_supervised!({Session, session_options(session)})

    assert_receive {:acp_fake_client_options, opts}
    assert opts[:resume_session_id] == nil
    assert_receive {:acp_status, %{status: :ready, acp_session_id: "acp-session-1"}}
  end

  test "cancel notifies the client and cancels pending permission calls" do
    session = session_fixture()

    pid =
      start_supervised!({
        Session,
        session_options(session)
      })

    assert_receive {:acp_fake_client_started, _, ^pid, _, _, _}
    _ = :sys.get_state(pid)
    assert :ok = Session.prompt(pid, "Wait")
    assert_receive {:acp_fake_prompt, _prompt_task, "acp-session-1", "Wait"}

    test_pid = self()

    permission_task =
      start_supervised!({
        Task,
        fn ->
          result = Session.request_permission(pid, %{}, [%{"optionId" => "allow"}])
          send(test_pid, {:permission_result, result})
        end
      })

    monitor = Process.monitor(permission_task)

    assert_receive {:acp_event, %{type: :permission, status: :pending}}
    assert :ok = Session.cancel(pid)
    assert_receive {:acp_fake_cancel, "acp-session-1"}
    assert_receive {:permission_result, {:ok, %{"outcome" => "cancelled"}}}

    assert_receive {:DOWN, ^monitor, :process, ^permission_task, :normal}
  end

  test "reports protocol diagnostics, prompt watchdogs, and invalid prompt responses" do
    session = session_fixture()
    pid = start_session_server(session)

    assert_receive {:acp_fake_client_started, _, ^pid, _, _, _}
    assert_receive {:acp_status, %{status: :ready}}

    assert {:error, :empty_prompt} = Session.prompt(pid, "  ")
    assert :ok = Session.prompt(pid, "Investigate")
    assert_receive {:acp_fake_prompt, prompt_task, "acp-session-1", "Investigate"}

    prompt_id = :sys.get_state(pid).active_prompt_id
    send(pid, {:prompt_watchdog, prompt_id, :waiting})

    assert_receive {:acp_status,
                    %{
                      status: :prompting,
                      prompt_warning: %{level: :waiting},
                      diagnostics: %{phase: :waiting_for_first_activity}
                    }}

    send(pid, {:acp_transport_log, "agent diagnostic\n"})

    {:error, decode_error} = Jason.decode("not-json")

    send(
      pid,
      {:acp_transport_protocol_error, {:invalid_json, decode_error}}
    )

    assert_receive {:acp_event, %{type: :log, text: "agent diagnostic\n"}}

    assert_receive {:acp_event,
                    %{
                      type: :error,
                      text: "Non-ACP output was received on stdout:" <> _details
                    }}

    send(prompt_task, {:complete_acp_fake_prompt, {:ok, :invalid}})
    assert_receive {:acp_event, %{type: :error, text: "ACP prompt returned an invalid response."}}
    assert_receive {:acp_status, %{status: :ready}}

    send(pid, {:acp_transport_exit, 17})
    assert_receive {:acp_fake_stop, :ready}
    assert_receive {:acp_event, %{type: :error, text: "ACP agent exited with status 17."}}
    assert_receive {:acp_status, %{status: :error}}
  end

  defp start_session_server(session) do
    start_supervised!({
      Session,
      session_options(session)
    })
  end

  defp session_fixture do
    %{
      id: unique_id(),
      status: "connecting",
      started_at: DateTime.utc_now(:second),
      remote_session_id: nil,
      acp_session_id: nil,
      last_error: nil,
      agent: %{
        id: unique_id(),
        name: "Fake Agent",
        executable: "agent-acp",
        args: ["serve"]
      },
      environment: %{id: unique_id(), status: "ready"}
    }
  end

  defp session_options(session) do
    [
      context: self(),
      session: session,
      registry: ACPRuntime.TestRegistry,
      session_supervisor: ACPRuntime.TestSessionSupervisor,
      task_supervisor: ACPRuntime.TestTaskSupervisor,
      process_runner: TestProcessRunner,
      client_module: ClientFake,
      credential_provider: CredentialFake,
      working_directory: "/workspace/repository",
      persistence: SessionPersistenceFake,
      notifier: {TestNotifier, self()}
    ]
  end

  defp unique_id, do: "test-#{System.unique_integer([:positive])}"
end
