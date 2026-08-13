defmodule ACPRuntime.JSONLinesTest do
  use ExUnit.Case, async: true

  alias ACPRuntime.JSONLines

  test "encodes one compact JSON-RPC message per line" do
    encoded = JSONLines.encode(%{"jsonrpc" => "2.0", "id" => 1}) |> IO.iodata_to_binary()

    assert String.ends_with?(encoded, "\n")
    refute String.trim_trailing(encoded) =~ "\n"
    assert Jason.decode!(String.trim_trailing(encoded)) == %{"jsonrpc" => "2.0", "id" => 1}
  end

  test "buffers partial messages and decodes multiple complete messages" do
    assert {[], ~s({"jsonrpc":"2.0"), []} =
             JSONLines.decode("", ~s({"jsonrpc":"2.0"))

    data = ~s(,"id":1}\n{"jsonrpc":"2.0","method":"session/update"}\r\npartial)

    assert {[first, second], "partial", []} =
             JSONLines.decode(~s({"jsonrpc":"2.0"), data)

    assert first["id"] == 1
    assert second["method"] == "session/update"
  end

  test "skips blank lines and reports non-object JSON messages" do
    data = "\n[]\n{\"jsonrpc\":\"2.0\",\"id\":2}\n"

    assert {[%{"id" => 2}], "", [{:invalid_message, "[]"}]} =
             JSONLines.decode("", data)
  end

  test "reports malformed complete lines and continues decoding" do
    data = "not-json\n{\"jsonrpc\":\"2.0\",\"id\":2}\n"

    assert {[%{"id" => 2}], "", [{:invalid_json, %Jason.DecodeError{}}]} =
             JSONLines.decode("", data)
  end

  test "rejects oversized complete and buffered messages" do
    oversized = String.duplicate("x", 2_000_001)

    assert {[], "", [{:message_too_large, 2_000_001}]} =
             JSONLines.decode("", oversized <> "\n")

    assert {[], "", [{:message_too_large, 2_000_001}]} =
             JSONLines.decode("", oversized)
  end
end
