defmodule ACPRuntime.ProcessTransportTest do
  use ExUnit.Case, async: true

  alias ACPRuntime.{ProcessTransport, TestProcessRunner}

  test "starts the agent behind an interactive shell and waits for its readiness marker" do
    {transport, broker, process, connect_pid} = connect_transport()

    assert_receive {:acp_transport_connected, ^process, ^connect_pid}
    assert_receive {:acp_transport_session_id, "remote-session-1"}
    assert ProcessTransport.connected?(transport)

    assert :ok = ProcessTransport.close(transport)
    ref = Process.monitor(broker)
    assert_receive {:DOWN, ^ref, :process, ^broker, :noproc}
    refute ProcessTransport.connected?(transport)
    assert {:error, :closed} = ProcessTransport.send_message("{}", transport)
    assert {:error, :closed} = ProcessTransport.receive_message(transport)
    assert :ok = ProcessTransport.close(transport)
  end

  test "writes newline-delimited messages and decodes fragmented process output" do
    {transport, broker, process, _connect_pid} = connect_transport()

    assert {:ok, ^transport} =
             ProcessTransport.send_message(~s({"jsonrpc":"2.0","id":1}), transport)

    assert_receive {:acp_process_write, ~s({"jsonrpc":"2.0","id":1}\n)}

    send(broker, {:stdout, process, ~s({"jsonrpc":"2.0",)})
    send(broker, {:stdout, process, ~s("id":2}\n{"jsonrpc":"2.0","method":"update"}\n)})

    assert {:ok, %{"id" => 2}, ^transport} = ProcessTransport.receive_message(transport)

    assert {:ok, %{"method" => "update"}, ^transport} =
             ProcessTransport.receive_message(transport)

    ProcessTransport.close(transport)
  end

  test "forwards stderr and protocol errors to the session owner" do
    {transport, broker, process, _connect_pid} = connect_transport()

    send(broker, {:stderr, process, "agent diagnostic\n"})
    send(broker, {:stdout, process, "not-json\n"})

    assert_receive {:acp_transport_log, "agent diagnostic\n"}
    assert_receive {:acp_transport_protocol_error, {:invalid_json, %Jason.DecodeError{}}}

    ProcessTransport.close(transport)
  end

  test "unblocks a waiting receiver when the agent exits" do
    {transport, broker, process, _connect_pid} = connect_transport()
    test_pid = self()

    receiver =
      start_supervised!({
        Task,
        fn ->
          send(test_pid, {:receive_result, ProcessTransport.receive_message(transport)})
        end
      })

    ref = Process.monitor(receiver)
    _ = :sys.get_state(broker)
    send(broker, {:exit, process, 17})

    assert_receive {:acp_transport_exit, 17}
    assert_receive {:receive_result, {:error, {:agent_exit, 17}}}

    assert_receive {:DOWN, ^ref, :process, ^receiver, :normal}
  end

  test "returns a startup timeout when the readiness marker never arrives" do
    test_pid = self()

    start_supervised!({
      Task,
      fn ->
        result = ProcessTransport.connect(transport_opts(test_pid, shell_startup_timeout: 10))
        send(test_pid, {:connect_result, result})
      end
    })

    assert_receive {:acp_process_started, _broker, "environment-1", _command, _opts, _process}
    assert_receive {:connect_result, {:error, :shell_startup_timeout}}
    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}
  end

  test "rejects invalid agent configuration before starting a process" do
    assert {:error, {:invalid_agent_config, _message}} =
             ProcessTransport.connect(transport_opts(self(), executable: nil, args: :not_a_list))

    refute_receive {:acp_process_started, _broker, _environment_id, _command, _opts, _process}
  end

  test "validates lifecycle options before starting a process" do
    assert {:error, {:invalid_agent_config, "session_owner must be a pid"}} =
             ProcessTransport.connect(transport_opts(self(), session_owner: :invalid))

    assert {:error, {:invalid_agent_config, "shell_startup_timeout must be a positive integer"}} =
             ProcessTransport.connect(transport_opts(self(), shell_startup_timeout: 0))

    refute_receive {:acp_process_started, _broker, _environment_id, _command, _opts, _process}
  end

  test "hands the runner the session identity the caller chose for the agent" do
    test_pid = self()

    start_supervised!({
      Task,
      fn ->
        ProcessTransport.connect(
          transport_opts(test_pid,
            process_session_id: "chosen-id",
            process_name: "Claude Code",
            process_metadata: %{"kind" => "acp"}
          )
        )
      end
    })

    # The host has to be able to label and address the agent's process on the
    # environment from the moment it spawns — that is the only record of it.
    assert_receive {:acp_process_started, _broker, _environment_id, _command, opts, _process}
    assert opts[:session_id] == "chosen-id"
    assert opts[:name] == "Claude Code"
    assert opts[:metadata] == %{"kind" => "acp"}
  end

  defp connect_transport do
    test_pid = self()

    connect_pid =
      start_supervised!({
        Task,
        fn ->
          result = ProcessTransport.connect(transport_opts(test_pid))
          send(test_pid, {:connect_result, self(), result})
        end
      })

    assert_receive {:acp_process_started, broker, "environment-1", command, opts, process}

    assert Enum.take(command, 4) == [
             "/bin/bash",
             "-ic",
             ~s(printf '%s\n' "$1"; shift; exec "$@"),
             "_"
           ]

    marker = Enum.at(command, 4)
    assert Enum.drop(command, 5) == ["agent-acp", "serve"]
    assert opts[:tty] == nil
    assert opts[:stdin] == true
    assert opts[:detachable] == true
    assert opts[:owner] == broker
    assert opts[:working_directory] == "/workspace/repository"
    assert opts[:environment] == %{"OPENAI_API_KEY" => "secret"}

    send(broker, {:stderr, process, "interactive shell warning\n"})
    send(broker, {:stdout, process, "shell profile output\n#{marker}"})
    send(broker, {:stdout, process, "\n"})

    assert_receive {:connect_result, ^connect_pid, {:ok, transport}}
    {transport, broker, process, connect_pid}
  end

  defp transport_opts(scope, overrides \\ []) do
    defaults = [
      scope: scope,
      environment_id: "environment-1",
      session_owner: scope,
      executable: "agent-acp",
      args: ["serve"],
      cwd: "/workspace/repository",
      environment: %{"OPENAI_API_KEY" => "secret"},
      process_runner: TestProcessRunner,
      shell_startup_timeout: 1_000
    ]

    Keyword.merge(defaults, overrides)
  end
end
