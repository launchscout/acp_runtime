defmodule ACPRuntime.ProcessTransportBroker do
  @moduledoc false

  use GenServer

  alias ACPRuntime.InteractiveShellStartup
  alias ACPRuntime.JSONLines

  @default_shell_startup_timeout 10_000

  def start(opts), do: GenServer.start(__MODULE__, opts)
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  def await_shell_ready(broker, timeout \\ @default_shell_startup_timeout) do
    GenServer.call(broker, :await_shell_ready, timeout + 1_000)
  catch
    :exit, reason -> {:error, {:shell_startup_transport_error, reason}}
  end

  def send_message(broker, message), do: GenServer.call(broker, {:send_message, message})
  def receive_message(broker), do: GenServer.call(broker, :receive_message, :infinity)

  @impl true
  def init(opts) do
    scope = Keyword.fetch!(opts, :scope)
    environment_id = Keyword.fetch!(opts, :environment_id)
    owner = Keyword.fetch!(opts, :session_owner)
    client = Keyword.fetch!(opts, :client)
    cwd = Keyword.fetch!(opts, :cwd)
    environment = Keyword.get(opts, :environment, %{})
    process_runner = Keyword.fetch!(opts, :process_runner)
    shell_timeout = Keyword.get(opts, :shell_startup_timeout, @default_shell_startup_timeout)

    result =
      with :ok <- validate_session_owner(owner),
           :ok <- validate_shell_timeout(shell_timeout),
           {:ok, {executable, args}} <- agent_command(opts),
           shell_startup = InteractiveShellStartup.new(),
           command = [
             "/bin/bash"
             | InteractiveShellStartup.shell_args(shell_startup, executable, args)
           ],
           {:ok, process} <-
             process_runner.start_process(scope, environment_id, command,
               stdin: true,
               detachable: true,
               owner: self(),
               working_directory: cwd,
               environment: environment,
               # The host may want the agent's process addressable and labelled
               # on the environment from the moment it spawns, rather than only
               # once the runner reports back.
               session_id: Keyword.get(opts, :process_session_id),
               name: Keyword.get(opts, :process_name),
               metadata: Keyword.get(opts, :process_metadata)
             ) do
        Process.monitor(owner)
        shell_timer = Process.send_after(self(), :shell_startup_timeout, shell_timeout)

        {:ok,
         %{
           scope: scope,
           environment_id: environment_id,
           owner: owner,
           client: client,
           process: process,
           process_runner: process_runner,
           buffer: "",
           messages: :queue.new(),
           receiver: nil,
           shell_startup: shell_startup,
           shell_timer: shell_timer,
           shell_waiter: nil,
           shell_error: nil
         }}
      end

    case result do
      {:ok, state} -> {:ok, state}
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call(:await_shell_ready, _from, %{shell_error: reason} = state)
      when not is_nil(reason) do
    {:stop, :normal, {:error, reason}, state}
  end

  def handle_call(:await_shell_ready, _from, %{shell_startup: nil} = state) do
    {:reply, :ok, state}
  end

  def handle_call(:await_shell_ready, from, state) do
    {:noreply, %{state | shell_waiter: from}}
  end

  def handle_call({:send_message, message}, _from, state) do
    reply = state.process_runner.process_write(state.process.pid, [message, "\n"])
    {:reply, normalize_write_reply(reply), state}
  end

  def handle_call(:receive_message, from, state) do
    case :queue.out(state.messages) do
      {{:value, message}, messages} ->
        {:reply, {:ok, message}, %{state | messages: messages}}

      {:empty, _messages} when is_nil(state.receiver) ->
        {:noreply, %{state | receiver: from}}

      {:empty, _messages} ->
        {:reply, {:error, :receiver_already_waiting}, state}
    end
  end

  @impl true
  def handle_info({:stdout, process, data}, state) do
    if same_process?(state.process, process),
      do: handle_stdout(data, state),
      else: {:noreply, state}
  end

  def handle_info({:stderr, process, data}, state) do
    if same_process?(state.process, process),
      do: handle_stderr(data, state),
      else: {:noreply, state}
  end

  def handle_info(:shell_startup_timeout, %{shell_startup: %InteractiveShellStartup{}} = state) do
    shell_startup_failed(state, :shell_startup_timeout)
  end

  def handle_info({:exit, process, code}, state) do
    if same_process?(state.process, process) do
      cond do
        state.shell_error ->
          {:noreply, state}

        state.shell_startup ->
          shell_startup_failed(state, {:shell_startup_exit, code})

        true ->
          send(state.owner, {:acp_transport_exit, code})
          {:stop, :normal, close_receiver(state, {:agent_exit, code})}
      end
    else
      {:noreply, state}
    end
  end

  def handle_info({:error, process, reason}, state) do
    if same_process?(state.process, process) do
      cond do
        state.shell_error ->
          {:noreply, state}

        state.shell_startup ->
          shell_startup_failed(state, {:shell_startup_transport_error, reason})

        true ->
          send(state.owner, {:acp_transport_error, reason})
          {:stop, :normal, close_receiver(state, {:transport_error, reason})}
      end
    else
      {:noreply, state}
    end
  end

  def handle_info({:DOWN, _ref, :process, owner, _reason}, %{owner: owner} = state) do
    {:stop, :normal, close_receiver(state, :closed)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp handle_stdout(_data, %{shell_error: reason} = state) when not is_nil(reason),
    do: {:noreply, state}

  defp handle_stdout(
         data,
         %{shell_startup: %InteractiveShellStartup{} = shell_startup} = state
       ) do
    case InteractiveShellStartup.push_stdout(shell_startup, data) do
      {:waiting, shell_startup} ->
        {:noreply, %{state | shell_startup: shell_startup}}

      {:ready, remaining} ->
        state = shell_ready(state)
        {:noreply, decode_stdout(state, remaining)}

      {:error, reason} ->
        shell_startup_failed(state, reason)
    end
  end

  defp handle_stdout(data, state), do: {:noreply, decode_stdout(state, data)}

  defp handle_stderr(_data, %{shell_error: reason} = state) when not is_nil(reason),
    do: {:noreply, state}

  defp handle_stderr(
         data,
         %{shell_startup: %InteractiveShellStartup{} = shell_startup} = state
       ) do
    case InteractiveShellStartup.push_stderr(shell_startup, data) do
      {:waiting, shell_startup} -> {:noreply, %{state | shell_startup: shell_startup}}
      {:error, reason} -> shell_startup_failed(state, reason)
    end
  end

  defp handle_stderr(data, state) do
    send(state.owner, {:acp_transport_log, data})
    {:noreply, state}
  end

  defp decode_stdout(state, ""), do: state

  defp decode_stdout(state, data) do
    {messages, buffer, errors} = JSONLines.decode(state.buffer, data)
    Enum.each(errors, &send(state.owner, {:acp_transport_protocol_error, &1}))
    Enum.reduce(messages, %{state | buffer: buffer}, &deliver_message(&2, &1))
  end

  defp shell_ready(state) do
    Process.cancel_timer(state.shell_timer)
    send(state.owner, {:acp_transport_connected, state.process, state.client})
    send(state.owner, {:acp_transport_session_id, state.process.session_id})
    if state.shell_waiter, do: GenServer.reply(state.shell_waiter, :ok)

    %{state | shell_startup: nil, shell_timer: nil, shell_waiter: nil}
  end

  defp shell_startup_failed(%{shell_waiter: nil} = state, reason) do
    Process.cancel_timer(state.shell_timer)
    cleanup_remote_process(state)
    {:noreply, %{state | shell_startup: nil, shell_timer: nil, shell_error: reason}}
  end

  defp shell_startup_failed(state, reason) do
    Process.cancel_timer(state.shell_timer)
    cleanup_remote_process(state)
    GenServer.reply(state.shell_waiter, {:error, reason})

    {:stop, :normal,
     %{state | shell_startup: nil, shell_timer: nil, shell_waiter: nil, shell_error: reason}}
  end

  defp deliver_message(%{receiver: nil} = state, message) do
    %{state | messages: :queue.in(message, state.messages)}
  end

  defp deliver_message(%{receiver: receiver} = state, message) do
    GenServer.reply(receiver, {:ok, message})
    %{state | receiver: nil}
  end

  defp close_receiver(%{receiver: nil} = state, _reason), do: state

  defp close_receiver(%{receiver: receiver} = state, reason) do
    GenServer.reply(receiver, {:error, reason})
    %{state | receiver: nil}
  end

  defp normalize_write_reply(:ok), do: :ok
  defp normalize_write_reply({:error, reason}), do: {:error, reason}
  defp normalize_write_reply(other), do: {:error, {:unexpected_result, other}}

  defp cleanup_remote_process(state) do
    state.process_runner.kill_process(
      state.scope,
      state.environment_id,
      state.process.session_id
    )
  end

  defp agent_command(opts) do
    executable = Keyword.get(opts, :executable)
    args = Keyword.get(opts, :args)

    cond do
      not is_binary(executable) or executable == "" ->
        {:error, {:invalid_agent_config, "executable must be a non-empty string"}}

      not is_list(args) or not Enum.all?(args, &is_binary/1) ->
        {:error, {:invalid_agent_config, "args must be a list of strings"}}

      true ->
        {:ok, {executable, args}}
    end
  end

  defp validate_session_owner(owner) when is_pid(owner), do: :ok

  defp validate_session_owner(_owner),
    do: {:error, {:invalid_agent_config, "session_owner must be a pid"}}

  defp validate_shell_timeout(timeout) when is_integer(timeout) and timeout > 0, do: :ok

  defp validate_shell_timeout(_timeout),
    do: {:error, {:invalid_agent_config, "shell_startup_timeout must be a positive integer"}}

  defp same_process?(%{ref: ref}, %{ref: ref}), do: true
  defp same_process?(process, process), do: true
  defp same_process?(_expected, _actual), do: false
end
