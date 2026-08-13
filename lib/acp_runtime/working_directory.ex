defmodule ACPRuntime.WorkingDirectory do
  @moduledoc "Resolves an absolute working directory through a process runner."

  @default_timeout 10_000
  @max_output_bytes 4_096

  def resolve(scope, environment_id, opts \\ []) do
    process_runner = Keyword.fetch!(opts, :process_runner)
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    with :ok <- validate_timeout(timeout),
         {:ok, process} <-
           process_runner.start_process(scope, environment_id, ["pwd"],
             stdin: false,
             # The Sprites exec API only sends the session ID that our adapter
             # waits for when the process is detachable. Without this, the
             # working-directory probe times out before the ACP agent starts.
             detachable: true,
             owner: self()
           ) do
      deadline = System.monotonic_time(:millisecond) + timeout
      result = await_result(process, "", deadline)

      # Detached Sprites execs provide output but do not reliably emit an exit
      # event on the attached stream. The probe has served its purpose as soon
      # as `pwd` returns a complete line, so clean up its remote session in
      # either case and preserve the resolution result.
      _ = process_runner.kill_process(scope, environment_id, process.session_id)
      result
    end
  end

  defp await_result(process, output, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:stdout, event_process, data} when is_binary(data) ->
        if same_process?(process, event_process) do
          output = output <> data

          cond do
            byte_size(output) > @max_output_bytes ->
              {:error, :working_directory_output_too_large}

            String.contains?(output, "\n") ->
              normalize_directory(output)

            true ->
              await_result(process, output, deadline)
          end
        else
          await_result(process, output, deadline)
        end

      {:stderr, _event_process, _data} ->
        await_result(process, output, deadline)

      {:exit, event_process, 0} ->
        if same_process?(process, event_process),
          do: normalize_directory(output),
          else: await_result(process, output, deadline)

      {:exit, event_process, code} ->
        if same_process?(process, event_process),
          do: {:error, {:working_directory_exit, code}},
          else: await_result(process, output, deadline)

      {:error, event_process, reason} ->
        if same_process?(process, event_process),
          do: {:error, {:working_directory_transport_error, reason}},
          else: await_result(process, output, deadline)
    after
      remaining -> {:error, :working_directory_timeout}
    end
  end

  defp normalize_directory(output) do
    directory = String.trim(output)

    if Path.type(directory) == :absolute and not String.contains?(directory, <<0>>) do
      {:ok, directory}
    else
      {:error, :invalid_working_directory_output}
    end
  end

  defp validate_timeout(timeout) when is_integer(timeout) and timeout > 0, do: :ok
  defp validate_timeout(_timeout), do: {:error, :invalid_timeout}

  defp same_process?(%{ref: ref}, %{ref: ref}), do: true
  defp same_process?(process, process), do: true
  defp same_process?(_expected, _actual), do: false
end
