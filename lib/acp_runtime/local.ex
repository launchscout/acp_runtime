defmodule ACPRuntime.Local do
  @moduledoc "Starts ACP sessions backed by local operating-system processes."

  alias ACPRuntime.{LocalCredentialProvider, LocalProcessRunner, MemoryPersistence, Session}

  def start_session(opts) do
    with {:ok, executable} <- required_binary(opts, :executable),
         {:ok, args} <- string_list(opts, :args, []),
         {:ok, working_directory} <- working_directory(opts),
         {:ok, environment} <- string_map(opts, :environment, %{}) do
      id = session_id()
      agent_name = Keyword.get(opts, :agent_name, Path.basename(executable))

      agent = %{id: "agent-#{id}", name: agent_name, executable: executable, args: args}
      target = %{id: "local", status: "ready"}

      session = %{
        id: id,
        status: "connecting",
        started_at: DateTime.utc_now(:second),
        remote_session_id: nil,
        acp_session_id: nil,
        last_error: nil,
        agent: agent,
        environment: target
      }

      context = %{environment: environment}

      runtime_opts = [
        registry: ACPRuntime.Registry,
        session_supervisor: ACPRuntime.SessionSupervisor,
        task_supervisor: ACPRuntime.TaskSupervisor,
        process_runner: LocalProcessRunner,
        credential_provider: LocalCredentialProvider,
        persistence: MemoryPersistence,
        notifier: {ACPRuntime.PubSubNotifier, pubsub: ACPRuntime.PubSub},
        working_directory: working_directory,
        client_options: [
          supervisor: ACPRuntime.SessionSupervisor,
          process_runner: LocalProcessRunner,
          client_info: %{
            "name" => "acp_runtime_web",
            "title" => "ACP Runtime Web",
            "version" => Application.spec(:acp_runtime, :vsn) |> to_string()
          }
        ]
      ]

      with {:ok, pid} <- Session.ensure_started(context, session, runtime_opts) do
        {:ok, %{session: session, pid: pid, session_state: Session.state(pid)}}
      end
    end
  end

  def subscribe(session_id) when is_binary(session_id) do
    Phoenix.PubSub.subscribe(ACPRuntime.PubSub, ACPRuntime.PubSubNotifier.topic(session_id))
  end

  defp required_binary(opts, key) do
    case Keyword.get(opts, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _other -> {:error, {:invalid_option, key}}
    end
  end

  defp string_list(opts, key, default) do
    case Keyword.get(opts, key, default) do
      values when is_list(values) ->
        if Enum.all?(values, &is_binary/1),
          do: {:ok, values},
          else: {:error, {:invalid_option, key}}

      _other ->
        {:error, {:invalid_option, key}}
    end
  end

  defp string_map(opts, key, default) do
    case Keyword.get(opts, key, default) do
      values when is_map(values) ->
        if Enum.all?(values, fn {name, value} -> is_binary(name) and is_binary(value) end),
          do: {:ok, values},
          else: {:error, {:invalid_option, key}}

      _other ->
        {:error, {:invalid_option, key}}
    end
  end

  defp working_directory(opts) do
    directory = opts |> Keyword.get(:working_directory, File.cwd!()) |> Path.expand()

    if File.dir?(directory),
      do: {:ok, directory},
      else: {:error, {:invalid_option, :working_directory}}
  end

  defp session_id do
    "session-" <> (:crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false))
  end
end
