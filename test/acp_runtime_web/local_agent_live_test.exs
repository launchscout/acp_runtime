defmodule ACPRuntimeWeb.LocalAgentLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint ACPRuntimeWeb.Endpoint

  test "launches a local agent and exercises the shared conversation component" do
    script = Path.expand("../support/fake_acp_agent.sh", __DIR__)
    {:ok, view, _html} = live(build_conn(), "/")

    assert has_element?(view, "#local-agent-launch-form")

    view
    |> form("#local-agent-launch-form",
      agent: %{
        executable: "/bin/sh",
        arguments: script,
        working_directory: File.cwd!(),
        environment: ""
      }
    )
    |> render_submit()

    assert has_element?(view, "#acp-conversation[data-role='acp-conversation']")

    %{pid: session_pid, session: %{id: session_id}} =
      :sys.get_state(view.pid).socket.assigns.agent_session

    :ok = ACPRuntime.Local.subscribe(session_id)

    if ACPRuntime.state(session_pid).status != :ready do
      assert_receive {:acp_status, %{status: :ready}}, 1_000
    end

    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#send-acp-prompt:not([disabled])")

    view
    |> form("#acp-prompt-form", acp_prompt: %{prompt: "Exercise the component"})
    |> render_submit()

    assert_receive {:acp_event, %{type: :agent}}, 1_000
    _ = :sys.get_state(view.pid)

    assert has_element?(
             view,
             "#acp-events [data-event-type='agent']",
             "Hello from the local ACP fixture."
           )

    view
    |> element("#terminate-acp-session")
    |> render_click()

    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#local-agent-launch-form")
  end
end
