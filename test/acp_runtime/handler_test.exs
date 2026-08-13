defmodule ACPRuntime.HandlerTest do
  use ExUnit.Case, async: true

  alias ACPRuntime.Handler

  test "initializes and accepts session updates" do
    assert {:ok, state} = Handler.init(session: self())
    assert state.session == self()
    assert {:ok, ^state} = Handler.handle_session_update("session-1", %{}, state)
  end
end
