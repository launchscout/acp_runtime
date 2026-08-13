defmodule ACPRuntime.ProcessTransport do
  @moduledoc "An ExMCP transport backed by a host-provided process runner."

  @behaviour ExMCP.Transport

  alias ACPRuntime.ProcessTransportBroker

  defstruct [:broker]

  @impl true
  def connect(opts) do
    timeout = Keyword.get(opts, :shell_startup_timeout, 10_000)

    with {:ok, broker} <-
           ProcessTransportBroker.start(Keyword.put(opts, :client, self())),
         :ok <- ProcessTransportBroker.await_shell_ready(broker, timeout) do
      {:ok, %__MODULE__{broker: broker}}
    end
  end

  @impl true
  def send_message(message, %__MODULE__{broker: broker} = state) when is_binary(message) do
    case ProcessTransportBroker.send_message(broker, message) do
      :ok -> {:ok, state}
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, {:normal, _call} -> {:error, :closed}
    :exit, {:noproc, _call} -> {:error, :closed}
    :exit, reason -> {:error, {:transport_exit, reason}}
  end

  @impl true
  def receive_message(%__MODULE__{broker: broker} = state) do
    case ProcessTransportBroker.receive_message(broker) do
      {:ok, message} -> {:ok, message, state}
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, {:normal, _call} -> {:error, :closed}
    :exit, {:noproc, _call} -> {:error, :closed}
    :exit, reason -> {:error, {:transport_exit, reason}}
  end

  @impl true
  def close(%__MODULE__{broker: broker}) do
    if Process.alive?(broker), do: GenServer.stop(broker, :normal)
    :ok
  catch
    :exit, _reason -> :ok
  end

  @impl true
  def connected?(%__MODULE__{broker: broker}), do: Process.alive?(broker)
end
