defmodule ACPRuntime.JSONLines do
  @moduledoc "Bounded newline-delimited JSON framing used by remote process transports."

  @max_message_bytes 2_000_000

  def encode(message) when is_map(message) do
    [Jason.encode_to_iodata!(message), "\n"]
  end

  def decode(buffer, data) when is_binary(buffer) and is_binary(data) do
    {tail, lines} =
      (buffer <> data)
      |> :binary.split("\n", [:global])
      |> List.pop_at(-1)

    {messages, errors} =
      Enum.reduce(lines, {[], []}, fn line, {messages, errors} ->
        line = trim_carriage_return(line)

        case decode_line(line) do
          :skip -> {messages, errors}
          {:ok, message} -> {[message | messages], errors}
          {:error, reason} -> {messages, [reason | errors]}
        end
      end)

    if byte_size(tail) > @max_message_bytes do
      errors = [{:message_too_large, byte_size(tail)} | errors]
      {Enum.reverse(messages), "", Enum.reverse(errors)}
    else
      {Enum.reverse(messages), tail, Enum.reverse(errors)}
    end
  end

  defp trim_carriage_return(line) do
    if byte_size(line) > 0 and :binary.last(line) == ?\r do
      binary_part(line, 0, byte_size(line) - 1)
    else
      line
    end
  end

  defp decode_line(""), do: :skip

  defp decode_line(line) when byte_size(line) > @max_message_bytes do
    {:error, {:message_too_large, byte_size(line)}}
  end

  defp decode_line(line) do
    case Jason.decode(line) do
      {:ok, message} when is_map(message) -> {:ok, message}
      {:ok, _other} -> {:error, {:invalid_message, line}}
      {:error, reason} -> {:error, {:invalid_json, reason}}
    end
  end
end
