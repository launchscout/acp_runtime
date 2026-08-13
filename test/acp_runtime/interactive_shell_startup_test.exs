defmodule ACPRuntime.InteractiveShellStartupTest do
  use ExUnit.Case, async: true

  alias ACPRuntime.InteractiveShellStartup

  test "builds a simple interactive shell command around the agent" do
    startup = InteractiveShellStartup.new(marker: "ready")

    assert InteractiveShellStartup.shell_args(startup, "opencode", ["acp"]) == [
             "-ic",
             ~s(printf '%s\n' "$1"; shift; exec "$@"),
             "_",
             "ready",
             "opencode",
             "acp"
           ]
  end

  test "generates a unique marker by default" do
    first = InteractiveShellStartup.new()
    second = InteractiveShellStartup.new()

    assert String.starts_with?(first.marker, "__ACP_RUNTIME_READY__")
    refute first.marker == second.marker
  end

  test "discards fragmented startup output and returns bytes after the marker" do
    startup = InteractiveShellStartup.new(marker: "ready")

    assert {:waiting, startup} =
             InteractiveShellStartup.push_stdout(startup, "bash startup\nrea")

    assert {:waiting, startup} =
             InteractiveShellStartup.push_stderr(startup, "job-control warning\n")

    assert {:ready, ~s({"jsonrpc":"2.0"}\n)} =
             InteractiveShellStartup.push_stdout(startup, ~s(dy\n{"jsonrpc":"2.0"}\n))
  end

  test "counts startup output across stdout and stderr" do
    startup = InteractiveShellStartup.new(marker: "ready", max_bytes: 10)

    assert {:waiting, startup} = InteractiveShellStartup.push_stdout(startup, "1234")
    assert {:waiting, startup} = InteractiveShellStartup.push_stderr(startup, "5678")

    assert {:error, {:shell_startup_output_too_large, 11}} =
             InteractiveShellStartup.push_stdout(startup, "901ready\n")
  end

  test "rejects excessive startup output on either stream" do
    startup = InteractiveShellStartup.new(marker: "ready", max_bytes: 4)

    assert {:error, {:shell_startup_output_too_large, 5}} =
             InteractiveShellStartup.push_stdout(startup, "12345")

    assert {:error, {:shell_startup_output_too_large, 5}} =
             InteractiveShellStartup.push_stderr(startup, "12345")
  end
end
