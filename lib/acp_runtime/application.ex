defmodule ACPRuntime.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:acp_runtime, :web_enabled, false) do
        [
          ACPRuntime.Supervisor,
          {Registry, keys: :unique, name: ACPRuntime.LocalProcessRegistry},
          {DynamicSupervisor, name: ACPRuntime.LocalProcessSupervisor, strategy: :one_for_one},
          {Phoenix.PubSub, name: ACPRuntime.PubSub},
          ACPRuntimeWeb.Endpoint
        ]
      else
        []
      end

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: ACPRuntime.ApplicationSupervisor
    )
  end

  @impl true
  def config_change(changed, _new, removed) do
    if Application.get_env(:acp_runtime, :web_enabled, false) do
      ACPRuntimeWeb.Endpoint.config_change(changed, removed)
    end

    :ok
  end
end
