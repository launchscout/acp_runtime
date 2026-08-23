defmodule ACPRuntime.LocalProcess do
  @moduledoc false

  use GenServer

  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :session_id)},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }
  end

  def start_link(opts) do
    session_id = Keyword.fetch!(opts, :session_id)

    GenServer.start_link(__MODULE__, opts,
      name: {:via, Registry, {ACPRuntime.LocalProcessRegistry, session_id}}
    )
  end

  def process(pid), do: GenServer.call(pid, :process)
  def write(pid, data), do: GenServer.call(pid, {:write, data})
  def stop(pid), do: GenServer.call(pid, :stop)

  @impl true
  def init(opts) do
    owner = Keyword.fetch!(opts, :owner)
    command = Keyword.fetch!(opts, :command)
    working_directory = Keyword.fetch!(opts, :working_directory)
    environment = Keyword.get(opts, :environment, %{})
    session_id = Keyword.fetch!(opts, :session_id)

    with :ok <- validate_owner(owner),
         :ok <- validate_command(command),
         :ok <- validate_working_directory(working_directory),
         :ok <- validate_environment(environment),
         {:ok, executable} <- resolve_executable(hd(command)),
         {:ok, port} <- open_port(executable, tl(command), working_directory, environment) do
      Process.monitor(owner)

      process = %{pid: self(), ref: make_ref(), session_id: session_id}
      {:ok, %{owner: owner, port: port, process: process, stopping?: false}}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call(:process, _from, state), do: {:reply, state.process, state}

  def handle_call({:write, data}, _from, state) do
    reply =
      if Port.info(state.port) do
        if Port.command(state.port, data), do: :ok, else: {:error, :closed}
      else
        {:error, :closed}
      end

    {:reply, reply, state}
  rescue
    ArgumentError -> {:reply, {:error, :closed}, state}
  end

  def handle_call(:stop, _from, state) do
    close_port(state.port)
    {:stop, :normal, :ok, %{state | stopping?: true}}
  end

  @impl true
  def handle_info({port, {:data, data}}, %{port: port} = state) do
    send(state.owner, {:stdout, state.process, data})
    {:noreply, state}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port, stopping?: false} = state) do
    send(state.owner, {:exit, state.process, status})
    {:stop, :normal, state}
  end

  def handle_info({port, {:exit_status, _status}}, %{port: port} = state) do
    {:stop, :normal, state}
  end

  def handle_info({:DOWN, _ref, :process, owner, _reason}, %{owner: owner} = state) do
    close_port(state.port)
    {:stop, :normal, %{state | stopping?: true}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    close_port(state.port)
    :ok
  end

  defp open_port(executable, args, working_directory, environment) do
    options = [
      :binary,
      :exit_status,
      :use_stdio,
      args: Enum.map(args, &String.to_charlist/1),
      cd: String.to_charlist(working_directory)
    ]

    options =
      if map_size(environment) == 0 do
        options
      else
        env = Enum.map(environment, fn {key, value} -> {to_charlist(key), to_charlist(value)} end)
        options ++ [env: env]
      end

    {:ok, Port.open({:spawn_executable, String.to_charlist(executable)}, options)}
  rescue
    error in [ArgumentError, ErlangError] ->
      {:error, {:process_start_failed, Exception.message(error)}}
  end

  defp resolve_executable(executable) do
    case System.find_executable(executable) do
      nil -> {:error, {:executable_not_found, executable}}
      path -> {:ok, path}
    end
  end

  defp validate_owner(owner) when is_pid(owner), do: :ok
  defp validate_owner(_owner), do: {:error, :invalid_owner}

  defp validate_command([executable | args])
       when is_binary(executable) and executable != "" and is_list(args) do
    if Enum.all?(args, &is_binary/1), do: :ok, else: {:error, :invalid_command}
  end

  defp validate_command(_command), do: {:error, :invalid_command}

  defp validate_working_directory(directory) when is_binary(directory) do
    if File.dir?(directory), do: :ok, else: {:error, {:invalid_working_directory, directory}}
  end

  defp validate_working_directory(_directory), do: {:error, :invalid_working_directory}

  defp validate_environment(environment) when is_map(environment) do
    if Enum.all?(environment, fn {key, value} -> is_binary(key) and is_binary(value) end),
      do: :ok,
      else: {:error, :invalid_environment}
  end

  defp validate_environment(_environment), do: {:error, :invalid_environment}

  defp close_port(port) do
    if Port.info(port), do: Port.close(port)
    :ok
  rescue
    ArgumentError -> :ok
  end
end
