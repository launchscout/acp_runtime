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

    send(
      view.pid,
      {:acp_event,
       %{
         id: "acp-event-markdown",
         type: :agent,
         text: "## Markdown response\n\nUses **bold text** and `code`."
       }}
    )

    _ = :sys.get_state(view.pid)

    assert has_element?(
             view,
             "#acp-event-markdown .acp-markdown h2",
             "Markdown response"
           )

    assert has_element?(view, "#acp-event-markdown .acp-markdown strong", "bold text")
    assert has_element?(view, "#acp-event-markdown .acp-markdown code", "code")

    send(
      view.pid,
      {:acp_event,
       %{
         "toolCallId" => "call-1",
         "title" => "git log --oneline -5 && ls",
         "status" => "in_progress",
         "content" => [
           %{
             "type" => "content",
             "content" => %{
               "type" => "text",
               "text" => "b2028b9 usable with a local cli agent\n"
             }
           }
         ],
         id: "acp-event-tool",
         type: :tool
       }}
    )

    _ = :sys.get_state(view.pid)

    assert has_element?(
             view,
             "#acp-events [data-event-type='tool'] pre",
             "b2028b9 usable with a local cli agent"
           )

    assert has_element?(
             view,
             "#acp-conversation script[data-phx-runtime-hook='ACPRuntimeWeb.ConversationComponent.KeepOpen']"
           )

    assert has_element?(
             view,
             "#acp-conversation script[data-phx-runtime-hook='ACPRuntimeWeb.ConversationComponent.SubmitOnEnter']"
           )

    assert has_element?(
             view,
             "#acp-event-tool-details[phx-hook='ACPRuntimeWeb.ConversationComponent.KeepOpen']"
           )

    assert has_element?(
             view,
             "#acp-prompt-input[phx-hook='ACPRuntimeWeb.ConversationComponent.SubmitOnEnter']"
           )

    view
    |> element("#terminate-acp-session")
    |> render_click()

    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#local-agent-launch-form")
  end

  test "prefills the launch form from :agent_process application config" do
    Application.put_env(:acp_runtime, :agent_process,
      executable: "opencode",
      args: ["acp", "--model", "test"],
      working_directory: File.cwd!(),
      environment: %{"ACP_TEST_ENV" => "yes"}
    )

    on_exit(fn -> Application.delete_env(:acp_runtime, :agent_process) end)

    {:ok, view, _html} = live(build_conn(), "/")

    assert has_element?(view, "#local-agent-executable[value='opencode']")

    assert view |> element("#local-agent-arguments") |> render() =~
             "acp\n--model\ntest"

    assert has_element?(view, "#local-agent-working-directory[value='#{File.cwd!()}']")
    assert view |> element("#local-agent-environment") |> render() =~ "ACP_TEST_ENV=yes"
  end
end
