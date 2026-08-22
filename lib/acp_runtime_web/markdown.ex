defmodule ACPRuntimeWeb.Markdown do
  @moduledoc false

  @container_tags ~w(a blockquote code del em h1 h2 h3 h4 h5 h6 li ol p pre strong table tbody td th thead tr ul)
  @void_tags ~w(br hr)

  @spec to_html(String.t()) :: Phoenix.HTML.safe()
  def to_html(markdown) when is_binary(markdown) do
    {_status, ast, _messages} =
      EarmarkParser.as_ast(markdown,
        code_class_prefix: "language-",
        gfm_tables: true,
        pure_links: false
      )

    {:safe, render_nodes(ast)}
  end

  defp render_nodes(nodes) when is_list(nodes), do: Enum.map(nodes, &render_node/1)

  defp render_node(text) when is_binary(text), do: escape(text)

  defp render_node({tag, attrs, children, _meta}) when tag in @container_tags do
    ["<", tag, render_attributes(tag, attrs), ">", render_nodes(children), "</", tag, ">"]
  end

  defp render_node({tag, attrs, _children, _meta}) when tag in @void_tags do
    ["<", tag, render_attributes(tag, attrs), ">"]
  end

  # Unknown and raw HTML tags are discarded, while their text remains escaped.
  defp render_node({_tag, _attrs, children, _meta}), do: render_nodes(children)
  defp render_node(_other), do: ""

  defp render_attributes(tag, attrs) do
    attrs
    |> Enum.flat_map(&safe_attribute(tag, &1))
    |> Enum.map(fn {name, value} -> [" ", name, "=\"", escape(value), "\""] end)
  end

  defp safe_attribute("a", {"href", href}) do
    if safe_href?(href), do: [{"href", String.trim(href)}], else: []
  end

  defp safe_attribute("a", {"title", title}), do: [{"title", title}]

  defp safe_attribute("code", {"class", classes}) do
    classes =
      classes
      |> String.split()
      |> Enum.filter(&Regex.match?(~r/\Alanguage-[a-zA-Z0-9_+-]+\z/, &1))
      |> Enum.join(" ")

    if classes == "", do: [], else: [{"class", classes}]
  end

  defp safe_attribute("ol", {"start", start}) do
    if Regex.match?(~r/\A\d+\z/, start), do: [{"start", start}], else: []
  end

  defp safe_attribute(_tag, _attribute), do: []

  defp safe_href?(href) do
    href = String.trim(href)

    not Regex.match?(~r/[\x00-\x20\x7f]/, href) and
      case URI.parse(href) do
        %URI{scheme: nil} -> true
        %URI{scheme: scheme} -> String.downcase(scheme) in ["http", "https", "mailto"]
      end
  end

  defp escape(value) do
    {:safe, escaped} = Phoenix.HTML.html_escape(value)
    escaped
  end
end
