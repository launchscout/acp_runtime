defmodule ACPRuntime.LocalTest do
  use ExUnit.Case, async: false

  alias ACPRuntime.{Local, Session}

  test "launches and interacts with an ACP agent through a local process" do
    script = Path.expand("../support/fake_acp_agent.sh", __DIR__)

    assert {:ok, %{pid: pid, session: session}} =
             Local.start_session(
               executable: "/bin/sh",
               args: [script],
               working_directory: File.cwd!()
             )

    monitor = Process.monitor(pid)
    assert :ok = Local.subscribe(session.id)
    assert_receive {:acp_status, %{status: :ready}}, 1_000

    assert :ok = Session.prompt(pid, "Say hello")
    assert_receive {:acp_event, %{type: :user, text: "Say hello"}}
    assert_receive {:acp_event, %{type: :agent, text: "Hello from the local ACP fixture."}}
    assert_receive {:acp_event, %{type: :turn, stop_reason: "end_turn"}}

    assert :ok = Session.stop(pid)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
  end
end
