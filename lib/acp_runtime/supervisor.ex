defmodule ACPRuntime.Supervisor do
  @moduledoc "Supervises the registry, tasks, and dynamic ACP session processes."

  use Supervisor

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    registry = Keyword.get(opts, :registry, ACPRuntime.Registry)
    session_supervisor = Keyword.get(opts, :session_supervisor, ACPRuntime.SessionSupervisor)
    task_supervisor = Keyword.get(opts, :task_supervisor, ACPRuntime.TaskSupervisor)

    children = [
      {Registry, keys: :unique, name: registry},
      {Task.Supervisor, name: task_supervisor},
      {DynamicSupervisor, name: session_supervisor, strategy: :one_for_one}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
