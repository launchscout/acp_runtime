defmodule ACPRuntime.WorkingDirectoryTest do
  use ExUnit.Case, async: true

  alias ACPRuntime.{TestProcessRunner, WorkingDirectory}

  test "resolves and validates the process working directory" do
    test_pid = self()

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            WorkingDirectory.resolve(test_pid, "environment-1", process_runner: TestProcessRunner)

          send(test_pid, {:working_directory_result, result})
        end
      })

    assert_receive {:acp_process_started, ^task, "environment-1", ["pwd"], opts, process}
    assert opts[:owner] == task
    assert opts[:stdin] == false
    assert opts[:detachable] == true

    send(task, {:stdout, process, "/workspace/repository\n"})

    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}
    assert_receive {:working_directory_result, {:ok, "/workspace/repository"}}
  end

  test "kills the process when resolution times out" do
    test_pid = self()

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            WorkingDirectory.resolve(test_pid, "environment-1",
              process_runner: TestProcessRunner,
              timeout: 10
            )

          send(test_pid, {:working_directory_result, result})
        end
      })

    assert_receive {:acp_process_started, ^task, "environment-1", ["pwd"], _opts, _process}
    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}
    assert_receive {:working_directory_result, {:error, :working_directory_timeout}}
  end

  test "accepts a valid directory when exit completes output without a newline" do
    test_pid = self()

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            WorkingDirectory.resolve(test_pid, "environment-1", process_runner: TestProcessRunner)

          send(test_pid, {:working_directory_result, result})
        end
      })

    assert_receive {:acp_process_started, ^task, "environment-1", ["pwd"], _opts, process}
    send(task, {:stdout, process, "/workspace/repository"})
    send(task, {:exit, process, 0})

    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}
    assert_receive {:working_directory_result, {:ok, "/workspace/repository"}}
  end

  test "ignores output from other processes and stderr" do
    test_pid = self()

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            WorkingDirectory.resolve(test_pid, "environment-1", process_runner: TestProcessRunner)

          send(test_pid, {:working_directory_result, result})
        end
      })

    assert_receive {:acp_process_started, ^task, "environment-1", ["pwd"], _opts, process}
    send(task, {:stdout, %{ref: make_ref()}, "/wrong/directory\n"})
    send(task, {:stderr, process, "shell warning"})
    send(task, {:stdout, process, "/workspace/repository\n"})

    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}
    assert_receive {:working_directory_result, {:ok, "/workspace/repository"}}
  end

  test "reports transport errors and rejects invalid timeouts" do
    test_pid = self()

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            WorkingDirectory.resolve(test_pid, "environment-1", process_runner: TestProcessRunner)

          send(test_pid, {:working_directory_result, result})
        end
      })

    assert_receive {:acp_process_started, ^task, "environment-1", ["pwd"], _opts, process}
    send(task, {:error, process, :connection_lost})

    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}

    assert_receive {:working_directory_result,
                    {:error, {:working_directory_transport_error, :connection_lost}}}

    assert {:error, :invalid_timeout} =
             WorkingDirectory.resolve(test_pid, "environment-1",
               process_runner: TestProcessRunner,
               timeout: 0
             )
  end

  test "rejects invalid output and non-zero exits" do
    assert_working_directory_error("relative/path\n", 0, :invalid_working_directory_output)
    assert_working_directory_error("", 17, {:working_directory_exit, 17})
  end

  test "bounds working-directory output" do
    test_pid = self()

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            WorkingDirectory.resolve(test_pid, "environment-1", process_runner: TestProcessRunner)

          send(test_pid, {:working_directory_result, result})
        end
      })

    assert_receive {:acp_process_started, ^task, "environment-1", ["pwd"], _opts, process}
    send(task, {:stdout, process, String.duplicate("x", 4_097)})

    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}
    assert_receive {:working_directory_result, {:error, :working_directory_output_too_large}}
  end

  defp assert_working_directory_error(output, exit_code, expected_error) do
    test_pid = self()

    task =
      start_supervised!({
        Task,
        fn ->
          result =
            WorkingDirectory.resolve(test_pid, "environment-1", process_runner: TestProcessRunner)

          send(test_pid, {:working_directory_result, result})
        end
      })

    assert_receive {:acp_process_started, ^task, "environment-1", ["pwd"], _opts, process}
    send(task, {:stdout, process, output})
    send(task, {:exit, process, exit_code})

    assert_receive {:acp_process_killed, "environment-1", "remote-session-1"}
    assert_receive {:working_directory_result, {:error, ^expected_error}}
  end
end
