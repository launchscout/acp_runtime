defmodule ACPRuntimeWeb.LocalAgentLive do
  @moduledoc false

  use ACPRuntimeWeb, :live_view

  alias ACPRuntime.Local
  alias ACPRuntimeWeb.{ConversationComponent, SessionActions}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Local ACP Agent",
       launch_form: launch_form(),
       launch_error: nil,
       agent_session: nil,
       agent_session_state: nil
     )}
  end

  @impl true
  def handle_event("launch_agent", %{"agent" => params}, socket) do
    with {:ok, arguments} <- parse_arguments(params["arguments"]),
         {:ok, environment} <- parse_environment(params["environment"]),
         {:ok, result} <-
           Local.start_session(
             executable: String.trim(params["executable"] || ""),
             args: arguments,
             working_directory: String.trim(params["working_directory"] || ""),
             environment: environment
           ),
         :ok <- Local.subscribe(result.session.id) do
      Process.monitor(result.pid)

      {:noreply,
       assign(socket,
         launch_error: nil,
         agent_session: result,
         agent_session_state: result.session_state
       )}
    else
      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:launch_form, Phoenix.Component.to_form(params, as: :agent))
         |> assign(:launch_error, format_launch_error(reason))}
    end
  end

  @impl true
  def handle_info(
        {:acp_status, state},
        %{assigns: %{agent_session: %{session: session}}} = socket
      ) do
    if state.session_id == session.id do
      send_update(ConversationComponent, id: "acp-conversation", session_state: state)
      {:noreply, assign(socket, :agent_session_state, state)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:acp_event, event}, %{assigns: %{agent_session: agent_session}} = socket)
      when not is_nil(agent_session) do
    send_update(ConversationComponent, id: "acp-conversation", acp_event: event)
    {:noreply, socket}
  end

  def handle_info({:acp_session_terminated, session_id}, socket) do
    case socket.assigns.agent_session do
      %{session: %{id: ^session_id}} -> {:noreply, clear_session(socket)}
      _other -> {:noreply, socket}
    end
  end

  def handle_info(
        {:DOWN, _ref, :process, pid, :normal},
        %{assigns: %{agent_session: %{pid: pid}}} = socket
      ) do
    {:noreply, clear_session(socket)}
  end

  def handle_info(
        {:DOWN, _ref, :process, pid, reason},
        %{assigns: %{agent_session: %{pid: pid}}} = socket
      ) do
    {:noreply,
     socket
     |> clear_session()
     |> assign(:launch_error, "The ACP session stopped: #{inspect(reason)}")}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <section :if={is_nil(@agent_session)} id="local-agent-launcher" class="acp-launcher">
        <div class="acp-launcher__intro">
          <span class="acp-launcher__eyebrow">ACP Runtime playground</span>
          <h1>Launch a local ACP agent</h1>
          <p>
            Start an ACP-compatible command over stdio and exercise the same conversation component used by host applications.
          </p>
        </div>

        <div
          :if={@launch_error}
          id="local-agent-launch-error"
          class="acp-alert acp-alert--error"
          role="alert"
        >
          {@launch_error}
        </div>

        <.form
          for={@launch_form}
          id="local-agent-launch-form"
          phx-submit="launch_agent"
          class="acp-launcher__form"
        >
          <label class="acp-field">
            <span>Executable</span>
            <input
              id="local-agent-executable"
              type="text"
              name={@launch_form[:executable].name}
              value={@launch_form[:executable].value}
              placeholder="codex-acp"
              required
            />
          </label>
          <label class="acp-field">
            <span>Arguments <small>one per line</small></span>
            <textarea id="local-agent-arguments" name={@launch_form[:arguments].name} rows="3">{@launch_form[:arguments].value}</textarea>
          </label>
          <label class="acp-field">
            <span>Working directory</span>
            <input
              id="local-agent-working-directory"
              type="text"
              name={@launch_form[:working_directory].name}
              value={@launch_form[:working_directory].value}
              required
            />
          </label>
          <label class="acp-field">
            <span>Additional environment <small>NAME=value, one per line</small></span>
            <textarea id="local-agent-environment" name={@launch_form[:environment].name} rows="3">{@launch_form[:environment].value}</textarea>
          </label>
          <p class="acp-launcher__note">
            The process inherits this server's environment. Additional values entered above override inherited variables.
          </p>
          <button id="launch-local-agent" type="submit" class="acp-button acp-button--primary">
            Launch agent
          </button>
        </.form>
      </section>

      <div :if={@agent_session && @agent_session_state} class="acp-workspace">
        <.live_component
          module={ConversationComponent}
          id="acp-conversation"
          session_id={@agent_session.session.id}
          session_state={@agent_session_state}
          agent_name={@agent_session.session.agent.name}
          action_adapter={SessionActions}
          action_context={@agent_session.pid}
        />
      </div>
    </Layouts.app>
    """
  end

  defp launch_form do
    defaults = Application.get_env(:acp_runtime, :agent_process, [])

    Phoenix.Component.to_form(
      %{
        "executable" => Keyword.get(defaults, :executable) || "",
        "arguments" => configured_arguments(Keyword.get(defaults, :args)),
        "working_directory" => Keyword.get(defaults, :working_directory) || File.cwd!(),
        "environment" => configured_environment(Keyword.get(defaults, :environment))
      },
      as: :agent
    )
  end

  defp configured_arguments(arguments) when is_list(arguments),
    do: Enum.join(arguments, "\n")

  defp configured_arguments(arguments) when is_binary(arguments), do: arguments

  defp configured_arguments(_other), do: ""

  defp configured_environment(environment) when is_map(environment),
    do: Enum.map_join(environment, "\n", fn {name, value} -> "#{name}=#{value}" end)

  defp configured_environment(_other), do: ""

  defp parse_arguments(value) when is_binary(value) do
    {:ok, split_nonempty_lines(value)}
  end

  defp parse_arguments(_value), do: {:error, :invalid_arguments}

  defp parse_environment(value) when is_binary(value) do
    Enum.reduce_while(split_nonempty_lines(value), {:ok, %{}}, fn line, {:ok, environment} ->
      case String.split(line, "=", parts: 2) do
        [name, value] when name != "" -> {:cont, {:ok, Map.put(environment, name, value)}}
        _other -> {:halt, {:error, {:invalid_environment_line, line}}}
      end
    end)
  end

  defp parse_environment(_value), do: {:error, :invalid_environment}

  defp split_nonempty_lines(value) do
    value
    |> String.split(~r/\R/u)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp clear_session(socket) do
    assign(socket, agent_session: nil, agent_session_state: nil)
  end

  defp format_launch_error({:invalid_environment_line, line}),
    do: "Invalid environment line: #{line}. Use NAME=value."

  defp format_launch_error({:invalid_option, :executable}), do: "Enter an agent executable."

  defp format_launch_error({:invalid_option, :working_directory}),
    do: "Choose an existing working directory."

  defp format_launch_error(reason), do: "Could not launch the ACP agent: #{inspect(reason)}"
end
