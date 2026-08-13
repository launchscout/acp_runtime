defmodule ACPRuntime.InteractiveShellStartup do
  @moduledoc "Separates interactive shell startup output from the ACP stdout stream."

  @default_max_bytes 64_000
  @marker_prefix "__ACP_RUNTIME_READY__"

  @enforce_keys [:marker, :marker_line, :max_bytes]
  defstruct marker: nil,
            marker_line: nil,
            max_bytes: nil,
            stdout: "",
            bytes_seen: 0

  def new(opts \\ []) do
    marker = Keyword.get_lazy(opts, :marker, &random_marker/0)

    %__MODULE__{
      marker: marker,
      marker_line: marker <> "\n",
      max_bytes: Keyword.get(opts, :max_bytes, @default_max_bytes)
    }
  end

  def shell_args(%__MODULE__{marker: marker}, executable, args) do
    script = ~s(printf '%s\n' "$1"; shift; exec "$@")
    ["-ic", script, "_", marker, executable | args]
  end

  def push_stdout(%__MODULE__{} = startup, data) when is_binary(data) do
    stdout = startup.stdout <> data

    case :binary.match(stdout, startup.marker_line) do
      {index, marker_size} ->
        startup_bytes = stderr_bytes(startup) + index

        if startup_bytes > startup.max_bytes do
          {:error, {:shell_startup_output_too_large, startup_bytes}}
        else
          offset = index + marker_size
          {:ready, binary_part(stdout, offset, byte_size(stdout) - offset)}
        end

      :nomatch ->
        startup = %{
          startup
          | stdout: stdout,
            bytes_seen: startup.bytes_seen + byte_size(data)
        }

        if startup.bytes_seen > startup.max_bytes do
          {:error, {:shell_startup_output_too_large, startup.bytes_seen}}
        else
          {:waiting, startup}
        end
    end
  end

  def push_stderr(%__MODULE__{} = startup, data) when is_binary(data) do
    startup = %{startup | bytes_seen: startup.bytes_seen + byte_size(data)}

    if startup.bytes_seen > startup.max_bytes do
      {:error, {:shell_startup_output_too_large, startup.bytes_seen}}
    else
      {:waiting, startup}
    end
  end

  defp stderr_bytes(startup), do: startup.bytes_seen - byte_size(startup.stdout)

  defp random_marker do
    random = :crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false)
    @marker_prefix <> random
  end
end
