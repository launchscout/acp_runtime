ExUnit.start()

{:ok, _supervisor} =
  ACPRuntime.Supervisor.start_link(
    name: ACPRuntime.TestSupervisor,
    registry: ACPRuntime.TestRegistry,
    session_supervisor: ACPRuntime.TestSessionSupervisor,
    task_supervisor: ACPRuntime.TestTaskSupervisor
  )
