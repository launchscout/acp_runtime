defmodule ACPRuntimeWeb.MarkdownTest do
  use ExUnit.Case, async: true

  alias ACPRuntimeWeb.Markdown

  test "renders common Markdown as safe HTML" do
    html =
      """
      ## Result

      Uses **bold**, `inline code`, and [a link](https://example.com).

      - first
      - second

      ```elixir
      IO.puts("hello")
      ```
      """
      |> Markdown.to_html()
      |> Phoenix.HTML.safe_to_string()

    assert html =~ "<h2>Result</h2>"
    assert html =~ "<strong>bold</strong>"
    assert html =~ "<code>inline code</code>"
    assert html =~ ~s(<a href="https://example.com">a link</a>)
    assert html =~ "<ul>"
    assert html =~ ~s(<code class="language-elixir">)
  end

  test "drops unsafe HTML and URL schemes" do
    html =
      """
      <script>alert("nope")</script>

      <strong onclick="alert('nope')">Still readable</strong>

      [unsafe](javascript:alert('nope'))
      """
      |> Markdown.to_html()
      |> Phoenix.HTML.safe_to_string()

    refute html =~ "<script"
    refute html =~ "onclick"
    refute html =~ "javascript:"
    assert html =~ "Still readable"
  end
end
