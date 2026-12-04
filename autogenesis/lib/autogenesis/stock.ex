defmodule Autogenesis.Stock do
  @moduledoc """
  DAYS-AND-SLOTS-PLAN §C — WHAT IS LEFT TO SELL OR HAND OUT (Sep 29 2026).

  A bake sale, a pop-up, a yard sale: the page's `checkout` action already
  counts stock down on every order – server-side, all-or-nothing – and it
  already DECLARES where that stock lives (`stock`, `stock_match_key`,
  `stock_field`) and where orders go (`record_to`). So there is no pointer
  here: under the four-way rule a platform action is its own declaration, and
  this module reads it (`component_reference.ex`, the moduledoc's test).

  What Mimi does with it:

    * the brief's line – "Brownies sold out · Lemon bars 2 left" – so the host
      and Ask Mimi see it where they already look;
    * a desk fact row once anything has sold out (no button: the list is the
      page's own, and the host restocks it there);
    * after the event, how much went: "Sold 48 across 12 orders".

  READ-ONLY, like every declaration the platform reads. Nothing here writes a
  stock row or an order. Counts only – no buyer's name ever leaves.
  """

  alias Autogenesis.{Collections, Sandbox}

  # "Running low" – a handful left of something that is not gone yet. The
  # host's own number when the shop's Cart says one (`low_at`, the host's
  # option since Oct 10 2026), else this.
  @low 3

  @label_fields ~w(name title label item emoji)

  @doc """
  Every limited-stock `checkout` on the page as `%{source, key, field, orders,
  lines, qty}` – the stock list, its match key and count field, the list
  orders are recorded in, and the order's line and quantity fields. One per
  stock list. [] when nothing on the page counts stock down.
  """
  def specs(ast) when is_map(ast) do
    ast
    |> Map.get("actions", %{})
    |> checkouts()
    |> Enum.flat_map(fn a ->
      case a["stock"] do
        s when is_binary(s) and s != "" ->
          [
            %{
              source: bare(s),
              key: to_string(a["stock_match_key"] || "id"),
              field: to_string(a["stock_field"] || "stock"),
              orders: (is_binary(a["record_to"]) && bare(a["record_to"])) || (is_binary(a["record_collection"]) && a["record_collection"]),
              lines: to_string(a["lines_field"] || "lines"),
              qty: to_string(a["line_qty_field"] || "qty")
            }
          ]

        _ ->
          []
      end
    end)
    |> Enum.uniq_by(& &1.source)
  rescue
    _ -> []
  end

  def specs(_), do: []

  @doc """
  The lists a `checkout` prices from without counting them down – a pop-up's
  menu (`price_list`), on or off a dish at a time. The host wrote them, so a
  copy of the event carries them (`Epochs.host_plan/1`; walk Oct 10 2026,
  F23: "Run it again" on Ember Kitchen came back with no menu).
  """
  def price_lists(ast) when is_map(ast) do
    ast
    |> Map.get("actions", %{})
    |> checkouts()
    |> Enum.flat_map(fn a ->
      case a["price_list"] do
        s when is_binary(s) and s != "" -> [bare(s)]
        _ -> []
      end
    end)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  def price_lists(_), do: []

  defp checkouts(%{} = actions), do: actions |> Map.values() |> Enum.flat_map(&checkout_steps/1)
  defp checkouts(_), do: []

  defp checkout_steps(%{"type" => "checkout"} = a), do: [a]
  defp checkout_steps(%{"type" => "sequence", "steps" => steps}) when is_list(steps), do: Enum.flat_map(steps, &checkout_steps/1)
  defp checkout_steps(%{"do" => steps}) when is_list(steps), do: Enum.flat_map(steps, &checkout_steps/1)
  defp checkout_steps(_), do: []

  defp bare("$state." <> rest), do: rest |> String.split(".") |> hd()
  defp bare(s), do: s

  @doc """
  Where the stock stands: `%{items: [%{item, left}], sold_out: [names], low:
  [%{item, left}], sold: n, orders: n}`, or nil when the page counts no stock.
  `state` is the synced state blob; a collection-backed list is read from its
  collection when the blob has none.
  """
  def summary(ast, state, build_id) do
    case specs(ast) do
      [] ->
        nil

      specs ->
        items =
          Enum.flat_map(specs, fn spec ->
            ast
            |> rows(state, build_id, spec.source)
            |> Enum.flat_map(fn row ->
              case {label(row), count(Map.get(row, spec.field))} do
                {l, n} when is_binary(l) and is_integer(n) -> [%{item: l, left: n}]
                _ -> []
              end
            end)
          end)

        orders =
          specs
          |> Enum.map(& &1.orders)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()
          |> Enum.flat_map(&rows(ast, state, build_id, &1))
          # A cancelled order is kept on the list (`void_order`'s mark) and
          # its stock went back on the table: it sold nothing.
          |> Enum.reject(&(is_map(&1) and Map.get(&1, "cancelled") == true))

        spec = hd(specs)
        low_at = low_at(ast)

        sold =
          orders
          |> Enum.flat_map(fn o -> List.wrap(Map.get(o, spec.lines)) end)
          |> Enum.map(fn l -> if is_map(l), do: count(Map.get(l, spec.qty)) || 1, else: 0 end)
          |> Enum.sum()

        %{
          items: items,
          sold_out: items |> Enum.filter(&(&1.left <= 0)) |> Enum.map(& &1.item),
          low: Enum.filter(items, &(&1.left > 0 and &1.left <= low_at)),
          sold: sold,
          orders: length(orders)
        }
    end
  rescue
    _ -> nil
  end

  defp low_at(ast) do
    Enum.find_value(Autogenesis.AstRoots.roots(ast), @low, &cart_low/1)
  end

  defp cart_low(%{"type" => "Cart", "low_at" => n}) when is_integer(n) and n > 0, do: n
  defp cart_low(%{} = node), do: Enum.find_value(Map.values(node), &cart_low/1)
  defp cart_low(list) when is_list(list), do: Enum.find_value(list, &cart_low/1)
  defp cart_low(_), do: nil

  @doc "The same for a build, read from its stored state."
  def for_build(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)
    state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})
    summary(ast, state, build.id)
  rescue
    _ -> nil
  end

  @doc """
  The brief's line: "Brownies sold out · Lemon bars 2 left". nil when nothing
  is gone or low.
  """
  def line(%{sold_out: out, low: low}) when out != [] or low != [] do
    gone =
      case out do
        [] -> []
        [one] -> ["#{one} sold out"]
        [a, b] -> ["#{a} and #{b} sold out"]
        many -> ["#{length(many)} things sold out"]
      end

    left = low |> Enum.take(2) |> Enum.map(&"#{&1.item} #{&1.left} left")
    Enum.join(gone ++ left, " · ")
  end

  def line(_), do: nil

  @doc "\"Sold 48 across 12 orders\" – nil before anything sold."
  def sold_line(%{sold: n, orders: o}) when is_integer(n) and n > 0 and is_integer(o) and o > 0,
    do: "Sold #{n} across #{o} order#{if o == 1, do: "", else: "s"}"

  def sold_line(_), do: nil

  # ── helpers ────────────────────────────────────────────────────────────────

  defp rows(ast, state, build_id, source) do
    case Map.get(state || %{}, source) do
      [_ | _] = rows ->
        Enum.filter(rows, &is_map/1)

      _ ->
        if is_integer(build_id) and collection?(ast, source),
          do: build_id |> Collections.list(source) |> Enum.filter(&is_map/1),
          else: []
    end
  end

  defp collection?(ast, name),
    do: Map.has_key?(Map.get(ast, "collections") || %{}, name) or Map.has_key?(Map.get(ast, "schemas") || %{}, name)

  defp label(row) do
    Enum.find_value(@label_fields, fn f ->
      case Map.get(row, f) do
        v when is_binary(v) -> if String.trim(v) != "", do: String.slice(String.trim(v), 0, 40)
        _ -> nil
      end
    end)
  end

  defp count(n) when is_integer(n), do: n
  defp count(n) when is_float(n), do: trunc(n)

  defp count(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, _} -> n
      _ -> nil
    end
  end

  defp count(_), do: nil

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}
end
