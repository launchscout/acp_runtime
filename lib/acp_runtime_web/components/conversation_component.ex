defmodule ACPRuntimeWeb.ConversationComponent do
  @moduledoc "A reusable LiveComponent for interacting with an ACP runtime session."

  use Phoenix.LiveComponent

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:prompt_form, prompt_form())
     |> assign(:prompt_error, nil)
     |> stream_configure(:events, dom_id: & &1.id)
     |> stream(:events, [])}
  end

  @impl true
  def update(%{acp_event: event}, socket) do
    {:ok, stream_insert(socket, :events, event)}
  end

  def update(%{session_state: session_state} = assigns, socket)
      when not is_map_key(assigns, :session_id) do
    {:ok, assign(socket, :session_state, session_state)}
  end

  def update(assigns, socket) do
    previous_session_id = socket.assigns[:session_id]
    socket = assign(socket, assigns)

    socket =
      if previous_session_id != socket.assigns.session_id do
        socket
        |> assign(:prompt_form, prompt_form())
        |> assign(:prompt_error, nil)
        |> stream(:events, socket.assigns.session_state[:events] || [], reset: true)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("send_prompt", %{"acp_prompt" => %{"prompt" => prompt}}, socket) do
    case socket.assigns.action_adapter.prompt(socket.assigns.action_context, prompt) do
      :ok ->
        {:noreply,
         socket
         |> assign(:prompt_form, prompt_form())
         |> assign(:prompt_error, nil)}

      {:error, :empty_prompt} ->
        {:noreply, assign(socket, :prompt_error, "Enter a prompt first.")}

      {:error, reason} ->
        {:noreply,
         assign(socket, :prompt_error, "Could not send prompt: #{format_reason(reason)}")}
    end
  end

  def handle_event("cancel_prompt", _params, socket) do
    case socket.assigns.action_adapter.cancel(socket.assigns.action_context) do
      :ok -> {:noreply, assign(socket, :prompt_error, nil)}
      {:error, reason} -> {:noreply, assign(socket, :prompt_error, format_reason(reason))}
    end
  end

  def handle_event(
        "resolve_permission",
        %{"request-id" => request_id, "option-id" => option_id},
        socket
      ) do
    with {request_id, ""} <- Integer.parse(request_id),
         :ok <-
           socket.assigns.action_adapter.resolve_permission(
             socket.assigns.action_context,
             request_id,
             option_id
           ) do
      {:noreply, assign(socket, :prompt_error, nil)}
    else
      :error ->
        {:noreply, assign(socket, :prompt_error, "That permission request is no longer valid.")}

      {:error, reason} ->
        {:noreply, assign(socket, :prompt_error, format_reason(reason))}

      {_request_id, _remainder} ->
        {:noreply, assign(socket, :prompt_error, "That permission request is no longer valid.")}
    end
  end

  def handle_event("terminate_session", _params, socket) do
    case socket.assigns.action_adapter.terminate(socket.assigns.action_context) do
      :ok ->
        send(self(), {:acp_session_terminated, socket.assigns.session_id})
        {:noreply, socket}

      {:error, reason} ->
        {:noreply,
         assign(socket, :prompt_error, "Could not stop session: #{format_reason(reason)}")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} data-role="acp-conversation" class="acp-conversation">
      <header class="acp-conversation__header">
        <div class="acp-conversation__mark" aria-hidden="true">✦</div>
        <div class="acp-conversation__heading">
          <p class="acp-conversation__title">{agent_title(@session_state, @agent_name)}</p>
          <div class="acp-conversation__status">
            <span class="acp-status-dot" data-status={@session_state.status}></span>
            <span>{status_label(@session_state.status)}</span>
          </div>
        </div>
        <button
          id="terminate-acp-session"
          type="button"
          phx-click="terminate_session"
          phx-target={@myself}
          data-confirm="Stop this agent session?"
          class="acp-button acp-button--quiet"
        >
          Stop
        </button>
      </header>

      <div
        :if={@session_state[:error]}
        id="acp-session-error"
        role="alert"
        class="acp-alert acp-alert--error"
      >
        {@session_state.error}
      </div>

      <div
        :if={@session_state[:prompt_warning]}
        id="acp-prompt-warning"
        role="status"
        class="acp-alert acp-alert--warning"
      >
        {@session_state.prompt_warning.message}
      </div>

      <div id="acp-events" phx-update="stream" class="acp-events">
        <div id="acp-events-empty" class="acp-events__empty">
          <span class="acp-events__empty-mark" aria-hidden="true">✦</span>
          <strong>Your agent is ready</strong>
          <span>Messages, plans, tool calls, and approvals will appear here.</span>
        </div>
        <.event_card
          :for={{dom_id, event} <- @streams.events}
          id={dom_id}
          event={event}
          target={@myself}
        />
      </div>

      <footer class="acp-composer">
        <p :if={@prompt_error} id="acp-prompt-error" class="acp-composer__error">
          {@prompt_error}
        </p>
        <.form
          for={@prompt_form}
          id="acp-prompt-form"
          phx-submit="send_prompt"
          phx-target={@myself}
          class="acp-composer__form"
        >
          <textarea
            id="acp-prompt-input"
            name={@prompt_form[:prompt].name}
            rows="3"
            placeholder={prompt_placeholder(@session_state.status)}
            disabled={@session_state.status != :ready}
            class="acp-composer__input"
          >{@prompt_form[:prompt].value}</textarea>
          <button
            :if={@session_state.status != :prompting}
            id="send-acp-prompt"
            type="submit"
            disabled={@session_state.status != :ready}
            class="acp-button acp-button--primary"
          >
            Send
          </button>
          <button
            :if={@session_state.status == :prompting}
            id="cancel-acp-prompt"
            type="button"
            phx-click="cancel_prompt"
            phx-target={@myself}
            class="acp-button acp-button--danger"
          >
            Cancel
          </button>
        </.form>
      </footer>
    </section>
    """
  end

  attr(:id, :string, required: true)
  attr(:event, :map, required: true)
  attr(:target, :any, required: true)

  defp event_card(assigns) do
    ~H"""
    <article id={@id} data-event-type={@event.type} class="acp-event">
      <%= case @event.type do %>
        <% :user -> %>
          <div class="acp-event__bubble acp-event__bubble--user">
            <p>{@event.text}</p>
          </div>
        <% :agent -> %>
          <div class="acp-event__bubble acp-event__bubble--agent">
            <p>{@event.text}</p>
          </div>
        <% :thought -> %>
          <details class="acp-event__details">
            <summary>Agent reasoning</summary>
            <p>{@event.text}</p>
          </details>
        <% :plan -> %>
          <div class="acp-event__panel acp-event__panel--plan">
            <strong>Plan</strong>
            <ul>
              <li :for={entry <- @event.entries}>
                <span aria-hidden="true">{plan_marker(entry)}</span>
                <span>{event_value(entry, "content")}</span>
              </li>
            </ul>
          </div>
        <% :tool -> %>
          <details class="acp-event__details acp-event__details--tool">
            <summary>
              <span>{tool_title(@event)}</span>
              <span class="acp-event__badge">{event_value(@event, "status") || "running"}</span>
            </summary>
            <pre :if={tool_content(@event) != ""}>{tool_content(@event)}</pre>
          </details>
        <% :permission -> %>
          <div class="acp-event__panel acp-event__panel--permission">
            <strong>Permission required</strong>
            <p>{tool_title(@event.tool_call)}</p>
            <div :if={@event.status == :pending} class="acp-event__actions">
              <button
                :for={option <- @event.options}
                type="button"
                phx-click="resolve_permission"
                phx-target={@target}
                phx-value-request-id={@event.request_id}
                phx-value-option-id={event_value(option, "optionId")}
                class="acp-button acp-button--permission"
              >
                {permission_label(option)}
              </button>
            </div>
            <p :if={@event.status != :pending} class="acp-event__resolution">
              {permission_status(@event)}
            </p>
          </div>
        <% :error -> %>
          <div class="acp-event__panel acp-event__panel--error">
            <p>{@event.text}</p>
          </div>
        <% :log -> %>
          <details class="acp-event__details">
            <summary>Agent diagnostic</summary>
            <pre>{@event.text}</pre>
          </details>
        <% :turn -> %>
          <div class="acp-event__turn">
            <span>{event_value(@event, "stop_reason") || "Turn complete"}</span>
          </div>
        <% _other -> %>
          <div class="acp-event__turn"><span>Agent update</span></div>
      <% end %>
    </article>
    """
  end

  defp prompt_form, do: Phoenix.Component.to_form(%{"prompt" => ""}, as: :acp_prompt)

  defp agent_title(%{agent_info: %{"title" => title}}, _fallback)
       when is_binary(title) and title != "",
       do: title

  defp agent_title(_state, fallback), do: fallback

  defp status_label(:connecting), do: "Connecting"
  defp status_label(:initializing), do: "Initializing"
  defp status_label(:creating_session), do: "Creating session"
  defp status_label(:ready), do: "Ready"
  defp status_label(:prompting), do: "Working"
  defp status_label(:error), do: "Needs attention"
  defp status_label(:stopped), do: "Stopped"
  defp status_label(status), do: status |> to_string() |> String.replace("_", " ")

  defp prompt_placeholder(:ready), do: "Ask the agent to work on this project…"
  defp prompt_placeholder(:prompting), do: "The agent is working…"
  defp prompt_placeholder(_status), do: "Waiting for the agent to connect…"

  defp event_value(map, key) when is_map(map) do
    atom_key =
      case key do
        "content" -> :content
        "label" -> :label
        "name" -> :name
        "optionId" -> :option_id
        "status" -> :status
        "stop_reason" -> :stop_reason
        "title" -> :title
        _other -> nil
      end

    Map.get(map, key) || (atom_key && Map.get(map, atom_key))
  end

  defp tool_title(event) do
    event_value(event, "title") || event_value(event, "name") ||
      Map.get(event, "toolCallId") || Map.get(event, :tool_call_id) || "Tool call"
  end

  defp tool_content(event) do
    event["content"] || event[:content] || event["rawOutput"] || ""
  end

  defp plan_marker(entry) do
    case event_value(entry, "status") do
      "completed" -> "✓"
      "in_progress" -> "●"
      _other -> "○"
    end
  end

  defp permission_label(option) do
    event_value(option, "name") || event_value(option, "label") ||
      event_value(option, "optionId") || "Continue"
  end

  defp permission_status(%{status: :resolved} = event),
    do: "Allowed with #{event[:selected] || "the selected option"}."

  defp permission_status(%{status: :cancelled}), do: "Permission request cancelled."
  defp permission_status(_event), do: "Permission request completed."

  defp format_reason({:not_ready, status}), do: "the agent is #{status_label(status)}"
  defp format_reason(reason), do: inspect(reason)
end
