defmodule ACPRuntime.ClientTest do
  use ExUnit.Case, async: false

  alias ACPRuntime.{Client, TestProcessRunner}

  test "initializes ExMCP and creates a session over the environment transport" do
    test_pid = self()
    environment = %{id: unique_id()}
    agent = %{executable: "agent-acp", args: ["serve"]}

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            Client.start_session(
              test_pid,
              environment,
              test_pid,
              agent,
              "/workspace/repository",
              %{"OPENAI_API_KEY" => "secret"},
              supervisor: ACPRuntime.TestSessionSupervisor,
              process_runner: TestProcessRunner
            )

          send(test_pid, {:client_start_result, result})
        end
      })

    monitor = Process.monitor(task)

    assert_receive {:acp_process_started, broker, environment_id, command, _opts, process}
    assert environment_id == environment.id
    marker = Enum.at(command, 4)
    send(broker, {:stdout, process, marker <> "\n"})

    assert_receive {:acp_process_write, initialize_json}
    initialize = Jason.decode!(initialize_json)
    assert initialize["method"] == "initialize"

    send_response(broker, process, initialize["id"], %{
      "protocolVersion" => 1,
      "agentCapabilities" => %{"loadSession" => true},
      "agentInfo" => %{"name" => "fake", "title" => "Fake Agent"}
    })

    assert_receive {:acp_client_initialized, client, %{"title" => "Fake Agent"},
                    %{"loadSession" => true}}

    assert_receive {:acp_process_write, new_session_json}
    new_session = Jason.decode!(new_session_json)

    assert new_session == %{
             "jsonrpc" => "2.0",
             "id" => new_session["id"],
             "method" => "session/new",
             "params" => %{"cwd" => "/workspace/repository", "mcpServers" => []}
           }

    send_response(broker, process, new_session["id"], %{"sessionId" => "acp-session-1"})

    assert_receive {:client_start_result,
                    {:ok, ^client, "acp-session-1", %{"title" => "Fake Agent"},
                     %{"loadSession" => true}}}

    assert_receive {:DOWN, ^monitor, :process, ^task, :normal}
    assert :ok = Client.stop(client, :ready)
  end

  test "loads the existing session when one is being resumed" do
    test_pid = self()
    environment = %{id: unique_id()}
    agent = %{executable: "agent-acp", args: ["serve"]}

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            Client.start_session(
              test_pid,
              environment,
              test_pid,
              agent,
              "/workspace/repository",
              %{},
              supervisor: ACPRuntime.TestSessionSupervisor,
              process_runner: TestProcessRunner,
              resume_session_id: "acp-session-1"
            )

          send(test_pid, {:client_start_result, result})
        end
      })

    monitor = Process.monitor(task)

    assert_receive {:acp_process_started, broker, _environment_id, command, _opts, process}
    send(broker, {:stdout, process, Enum.at(command, 4) <> "\n"})

    assert_receive {:acp_process_write, initialize_json}

    send_response(broker, process, Jason.decode!(initialize_json)["id"], %{
      "protocolVersion" => 1,
      "agentCapabilities" => %{"loadSession" => true},
      "agentInfo" => %{"name" => "fake", "title" => "Fake Agent"}
    })

    assert_receive {:acp_client_initialized, client, _info, _caps}

    # The agent still holds this conversation, so resuming has to load it rather
    # than starting the user over with an empty transcript.
    assert_receive {:acp_process_write, load_session_json}
    load_session = Jason.decode!(load_session_json)

    assert load_session["method"] == "session/load"
    assert load_session["params"]["sessionId"] == "acp-session-1"
    assert load_session["params"]["cwd"] == "/workspace/repository"

    send_response(broker, process, load_session["id"], %{})

    assert_receive {:client_start_result, {:ok, ^client, "acp-session-1", _info, _caps}}
    assert_receive {:DOWN, ^monitor, :process, ^task, :normal}
    assert :ok = Client.stop(client, :ready)
  end

  test "falls back to a new session when the agent will not load the old one" do
    test_pid = self()
    environment = %{id: unique_id()}
    agent = %{executable: "agent-acp", args: ["serve"]}

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            Client.start_session(
              test_pid,
              environment,
              test_pid,
              agent,
              "/workspace/repository",
              %{},
              supervisor: ACPRuntime.TestSessionSupervisor,
              process_runner: TestProcessRunner,
              resume_session_id: "expired-session"
            )

          send(test_pid, {:client_start_result, result})
        end
      })

    monitor = Process.monitor(task)

    assert_receive {:acp_process_started, broker, _environment_id, command, _opts, process}
    send(broker, {:stdout, process, Enum.at(command, 4) <> "\n"})

    assert_receive {:acp_process_write, initialize_json}

    send_response(broker, process, Jason.decode!(initialize_json)["id"], %{
      "protocolVersion" => 1,
      "agentCapabilities" => %{"loadSession" => true},
      "agentInfo" => %{"name" => "fake", "title" => "Fake Agent"}
    })

    assert_receive {:acp_client_initialized, client, _info, _caps}

    assert_receive {:acp_process_write, load_session_json}
    load_session = Jason.decode!(load_session_json)
    assert load_session["method"] == "session/load"

    # The agent has since expired the session. A resume it can't honour still
    # has to leave the user with a working agent, not a failed connect.
    send_error_response(broker, process, load_session["id"], -32_602, "Session not found")

    assert_receive {:acp_process_write, new_session_json}
    new_session = Jason.decode!(new_session_json)
    assert new_session["method"] == "session/new"

    send_response(broker, process, new_session["id"], %{"sessionId" => "acp-session-2"})

    assert_receive {:client_start_result, {:ok, ^client, "acp-session-2", _info, _caps}}
    assert_receive {:DOWN, ^monitor, :process, ^task, :normal}
    assert :ok = Client.stop(client, :ready)
  end

  test "normalizes client exits and stops clients during initialization" do
    dead_client =
      start_supervised!({
        Task,
        fn ->
          receive do
            :stop -> :ok
          end
        end
      })

    ref = Process.monitor(dead_client)
    send(dead_client, :stop)
    assert_receive {:DOWN, ^ref, :process, ^dead_client, :normal}

    assert {:error, {:client_exit, _reason}} =
             Client.prompt(dead_client, "session-1", "hello")

    initializing_client =
      start_supervised!({
        Task,
        fn ->
          receive do
            :stop -> :ok
          end
        end
      })

    initializing_ref = Process.monitor(initializing_client)

    assert :ok = Client.stop(initializing_client, :initializing)
    assert_receive {:DOWN, ^initializing_ref, :process, ^initializing_client, :killed}
    assert :ok = Client.stop(nil, :connecting)
  end

  defp send_response(broker, process, id, result) do
    response = Jason.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => result})
    send(broker, {:stdout, process, response <> "\n"})
  end

  defp send_error_response(broker, process, id, code, message) do
    response =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => id,
        "error" => %{"code" => code, "message" => message}
      })

    send(broker, {:stdout, process, response <> "\n"})
  end

  defp unique_id, do: "test-#{System.unique_integer([:positive])}"
end
