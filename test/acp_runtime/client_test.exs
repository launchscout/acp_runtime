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

  defp unique_id, do: "test-#{System.unique_integer([:positive])}"
end
