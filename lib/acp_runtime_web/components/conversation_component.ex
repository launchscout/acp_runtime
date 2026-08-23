defmodule ACPRuntimeWeb.ConversationComponent do
  @moduledoc "A reusable LiveComponent for interacting with an ACP runtime session."

  use Phoenix.LiveComponent

  alias ACPRuntimeWeb.Markdown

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
      <script :type={Phoenix.LiveView.ColocatedHook} name=".KeepOpen" runtime>
        {
            mounted() {
              this.el.addEventListener("toggle", () => {
                this.expanded = this.el.open
              })
            },
            updated() {
              if (this.expanded !== undefined && this.el.open !== this.expanded) {
                this.el.open = this.expanded
              }
            }
          }
      </script>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".SubmitOnEnter" runtime>
        {
            mounted() {
              this.el.addEventListener("keydown", (event) => {
                if (
                  event.key === "Enter" &&
                  !event.shiftKey &&
                  !event.isComposing &&
                  !event.ctrlKey &&
                  !event.metaKey
                ) {
                  event.preventDefault()
                  if (!this.el.disabled && this.el.form) {
                    this.el.form.requestSubmit()
                  }
                }
              })
            }
          }
      </script>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".AutoScroll" runtime>
        {
            mounted() {
              const threshold = 80
              const nearBottom = () => {
                return this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < threshold
              }

              this.pinned = true
              this.observer = new MutationObserver(() => {
                if (this.pinned) {
                  this.el.scrollTop = this.el.scrollHeight
                }
              })

              this.el.addEventListener(
                "scroll",
                () => {
                  this.pinned = nearBottom()
                },
                { passive: true }
              )

              this.el.scrollTop = this.el.scrollHeight
              this.observer.observe(this.el, {
                childList: true,
                subtree: true,
                characterData: true
              })
            },
            destroyed() {
              this.observer.disconnect()
            }
          }
      </script>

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

      <div id="acp-events" phx-update="stream" phx-hook=".AutoScroll" class="acp-events">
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
            phx-hook=".SubmitOnEnter"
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
          <div class="acp-event__bubble acp-event__bubble--agent acp-markdown">
            {Markdown.to_html(@event.text)}
          </div>
        <% :thought -> %>
          <details id={"#{@id}-details"} class="acp-event__details" phx-hook=".KeepOpen">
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
          <details
            id={"#{@id}-details"}
            class="acp-event__details acp-event__details--tool"
            phx-hook=".KeepOpen"
          >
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
          <details id={"#{@id}-details"} class="acp-event__details" phx-hook=".KeepOpen">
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
    event
    |> then(&(&1["content"] || &1[:content] || &1["rawOutput"] || &1[:raw_output]))
    |> format_tool_content()
  end

  defp format_tool_content(nil), do: ""
  defp format_tool_content(content) when is_binary(content), do: content

  defp format_tool_content(content) when is_list(content) do
    Enum.map_join(content, "\n", &format_tool_content/1)
  end

  defp format_tool_content(%{} = block) do
    case block["type"] || block[:type] do
      "content" ->
        format_tool_content(block["content"] || block[:content])

      "text" ->
        format_tool_content(block["text"] || block[:text])

      "diff" ->
        format_diff_content(block)

      "terminal" ->
        "Terminal: #{block["terminalId"] || block[:terminal_id] || "unknown"}"

      _other ->
        format_structured_content(block)
    end
  end

  defp format_tool_content(content) when is_integer(content), do: Integer.to_string(content)
  defp format_tool_content(content) when is_float(content), do: Float.to_string(content)
  defp format_tool_content(content) when is_boolean(content), do: to_string(content)
  defp format_tool_content(content), do: inspect(content, pretty: true)

  defp format_diff_content(block) do
    path = block["path"] || block[:path]
    old_text = block["oldText"] || block[:old_text]
    new_text = block["newText"] || block[:new_text]

    [
      if(path, do: "Diff: #{path}"),
      if(old_text, do: "--- old\n#{old_text}"),
      if(new_text, do: "+++ new\n#{new_text}")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  defp format_structured_content(content) do
    case Jason.encode(content, pretty: true) do
      {:ok, encoded} -> encoded
      {:error, _reason} -> inspect(content, pretty: true)
    end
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
