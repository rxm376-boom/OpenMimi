defmodule Autogenesis.Orders do
  @moduledoc """
  WALKS-37-40-PLAN §4 — A SHOP IS NOT A PARTY.

  At the bake sale (WALK-LOG Journey 40) buyers were treated like party
  guests: a "Join" sheet stood between them and their order, they got no
  confirmation of what they bought, an unpaid order did not keep the event in
  front of the host, and Run it again offered "people who came". This module
  is the platform's reading of a page's ORDERS – every `checkout` action that
  records them, with or without limited stock (`Autogenesis.Stock` reads the
  stock half) – and what Mimi does with it:

    * the order confirmation (`placed/5`): "Your order – 3 × Cider donuts,
      1 × Hand pie – $23.50", with what the buyer picked on the form
      ("Pickup window: 10–11am"), in the host's words ("order.email"). Push
      for an account with the app, else email under the email rule
      (`GuestConfirm` kind "order") – the buyer's own address, typed on their
      own device;
    * the orders not marked paid (`unpaid/3`), for the desk's watcher, when
      the order carries a "paid" field the host ticks;
    * the buyers (`buyer_keys/1`), whom Run it again invites instead of
      "who came".

  READ-ONLY over the page's own lists, like every declaration the platform
  reads: nothing here writes an order. A checkout is its own declaration (the
  four-way rule in `component_reference.ex`), so there is no pointer.
  """

  require Logger

  alias Autogenesis.{Collections, Sandbox}

  @label_fields ~w(name title label item emoji)

  @doc """
  Every `checkout` on the page that records orders, as `%{orders, lines, qty,
  match, price, total, paid, stock, stock_key, contact_locals}` – where the
  orders go, the line fields, the stock list a line names (nil without
  stock), and the order's "paid" field when its payload carries one. One per
  order list.
  """
  def specs(ast) when is_map(ast) do
    locals = contact_locals(ast)

    ast
    |> Map.get("actions", %{})
    |> checkouts()
    |> Enum.flat_map(fn a ->
      orders = (is_binary(a["record_to"]) && bare(a["record_to"])) || (is_binary(a["record_collection"]) && a["record_collection"])
      payload = if is_map(a["order_payload"]), do: a["order_payload"], else: %{}

      # What the buyer picked on the order form: the payload fields fed by
      # this device's own inputs, minus their name and contact.
      picked =
        for {k, v} <- payload,
            is_binary(v),
            String.starts_with?(v, "$local."),
            String.replace_prefix(v, "$local.", "") not in locals,
            do: k

      if is_binary(orders) and orders != "" do
        [
          %{
            orders: orders,
            lines: to_string(a["lines_field"] || "lines"),
            qty: to_string(a["line_qty_field"] || "qty"),
            match: to_string(a["line_match_field"] || "id"),
            price: to_string(a["line_price_field"] || "price"),
            total: to_string(a["total_field"] || "total"),
            paid: if(Map.has_key?(payload, "paid"), do: "paid"),
            stock: (is_binary(a["stock"]) && a["stock"] != "" && bare(a["stock"])) || (is_binary(a["price_list"]) && bare(a["price_list"])) || nil,
            stock_key: to_string(a["stock_match_key"] || a["price_match_key"] || "id"),
            picked: picked
          }
        ]
      else
        []
      end
    end)
    |> Enum.uniq_by(& &1.orders)
  rescue
    _ -> []
  end

  def specs(_), do: []

  @doc "Does the page take orders at all?"
  def shop?(ast), do: specs(ast) != []

  # The $local keys a ContactCapture fills from the buyer's own name and
  # email ("from": "caller_name" / "caller_email") – the declaration of which
  # fields are WHO, so the confirmation never echoes them back as a choice.
  defp contact_locals(ast) do
    ast
    |> collect(fn
      %{"bind" => "$local." <> key, "from" => from} when from in ["caller_name", "caller_email"] -> [key]
      _ -> []
    end)
  end

  @doc """
  The ContactCapture fields that say who is ordering: `%{name: local_key,
  email: local_key}` (either nil). The app reads the same declaration to name
  the buyer at the order instead of a join sheet.
  """
  def contact_fields(ast) when is_map(ast) do
    pairs =
      collect(ast, fn
        %{"bind" => "$local." <> key, "from" => from} when from in ["caller_name", "caller_email"] -> [{from, key}]
        _ -> []
      end)

    %{name: Enum.find_value(pairs, fn {f, k} -> if f == "caller_name", do: k end), email: Enum.find_value(pairs, fn {f, k} -> if f == "caller_email", do: k end)}
  end

  def contact_fields(_), do: %{name: nil, email: nil}

  defp collect(node, fun) when is_map(node), do: fun.(node) ++ Enum.flat_map(Map.values(node), &collect(&1, fun))
  defp collect(list, fun) when is_list(list), do: Enum.flat_map(list, &collect(&1, fun))
  defp collect(_, _), do: []

  defp checkouts(%{} = actions), do: actions |> Map.values() |> Enum.flat_map(&checkout_steps/1)
  defp checkouts(_), do: []

  defp checkout_steps(%{"type" => "checkout"} = a), do: [a]
  defp checkout_steps(%{"type" => "sequence", "steps" => steps}) when is_list(steps), do: Enum.flat_map(steps, &checkout_steps/1)
  defp checkout_steps(%{"do" => steps}) when is_list(steps), do: Enum.flat_map(steps, &checkout_steps/1)
  defp checkout_steps(_), do: []

  defp bare("$state." <> rest), do: rest |> String.split(".") |> hd()
  defp bare(s), do: s

  # ── the confirmation ──────────────────────────────────────────────────────

  @doc """
  An order just landed (`ActionExecutor`'s checkout): confirm it to the buyer,
  off the writer – a push for an account with the app, else an email to an
  address they gave themselves. `action` is the checkout step, `order` the
  record it wrote, `state` the page state it was written against.
  """
  def placed(build_id, buyer, action, order, state) when is_integer(build_id) and is_map(order) do
    key = to_string(Map.get(order, "customer_token") || buyer || "")

    if key != "" do
      Task.start(fn -> confirm(build_id, key, action, order, state) end)
    end

    :ok
  rescue
    _ -> :ok
  end

  def placed(_, _, _, _, _), do: :ok

  @doc false
  # Synchronous, for the tests.
  def confirm(build_id, key, action, order, state) do
    build = Sandbox.get_build!(build_id)

    if key in Autogenesis.Rsvps.host_keys(build) do
      :skip
    else
      ast = Jason.decode!(build.raw_code || "{}")
      spec = Enum.find(specs(ast), &(&1.orders == order_list(action))) || hd(specs(ast) ++ [nil])
      words = Autogenesis.Words.text(build, "order.email", Autogenesis.GuestConfirm.fact_vars(build))
      text = Enum.join([words | order_lines(order, spec, state, build)], "\n")

      case Integer.parse(key) do
        {uid, ""} ->
          if Autogenesis.Notifications.has_app?(uid),
            do: Autogenesis.HostNotify.user(uid, build, text, %{"kind" => "order"}),
            else: Autogenesis.GuestConfirm.deliver(build, key, "order", text: text)

        _ ->
          Autogenesis.GuestConfirm.deliver(build, key, "order", text: text)
      end

      Autogenesis.Funnel.track("order_confirmed", %{build_id: build.id, props: %{"lines" => length(List.wrap(Map.get(order, (spec && spec.lines) || "lines")))}})
      :ok
    end
  rescue
    e ->
      Logger.warning("Orders: confirmation for build #{build_id} failed: #{Exception.message(e)}")
      :skip
  end

  defp order_list(action) do
    (is_binary(action["record_to"]) && bare(action["record_to"])) || action["record_collection"]
  end

  @doc """
  Pure: the order in lines – "Your order: 3 × Cider donuts, 1 × Hand pie –
  $23.50" and then each thing the buyer picked ("Pickup window: 10–11am").
  An item's name is the page's own (the stock row the line names), never the
  device's, and falls back to the line's.
  """
  def order_lines(order, spec, state, build) when is_map(order) do
    spec = spec || %{lines: "lines", qty: "qty", match: "id", total: "total", stock: nil, stock_key: "id", picked: []}
    stock = if is_binary(spec.stock), do: List.wrap(Map.get(state || %{}, spec.stock)), else: []

    items =
      order
      |> Map.get(spec.lines)
      |> List.wrap()
      |> Enum.filter(&is_map/1)
      |> Enum.map(fn line ->
        row = Enum.find(stock, &(is_map(&1) and to_string(Map.get(&1, spec.stock_key)) == to_string(Map.get(line, spec.match))))
        name = (is_map(row) && label(row)) || label(line) || "Item"
        "#{qty(Map.get(line, spec.qty))} × #{name}"
      end)

    total =
      case Map.get(order, spec.total) do
        n when is_number(n) -> Autogenesis.Money.format(tidy(n), Map.get(build || %{}, :cost_currency))
        _ -> nil
      end

    head =
      case {items, total} do
        {[], nil} -> []
        {[], t} -> ["Your order: #{t}"]
        {l, nil} -> ["Your order: #{Enum.join(l, ", ")}"]
        {l, t} -> ["Your order: #{Enum.join(l, ", ")} – #{t}"]
      end

    picked =
      for k <- Map.get(spec, :picked, []),
          v = Map.get(order, k),
          is_binary(v) and String.trim(v) != "",
          do: "#{humanize(k)}: #{String.trim(v)}"

    head ++ picked
  end

  defp qty(n) when is_integer(n) and n > 0, do: n
  defp qty(n) when is_float(n) and n > 0, do: trunc(n)
  defp qty(_), do: 1

  defp tidy(n) when is_float(n), do: if(n == Float.round(n), do: trunc(n), else: n)
  defp tidy(n), do: n

  defp humanize(key) do
    case key |> to_string() |> String.replace("_", " ") |> String.trim() do
      "" -> "Picked"
      <<first::utf8, rest::binary>> -> String.upcase(<<first::utf8>>) <> rest
    end
  end

  defp label(row) when is_map(row) do
    Enum.find_value(@label_fields, fn f ->
      case Map.get(row, f) do
        v when is_binary(v) -> if String.trim(v) != "", do: String.slice(String.trim(v), 0, 40)
        _ -> nil
      end
    end)
  end

  defp label(_), do: nil

  # ── the orders, read ──────────────────────────────────────────────────────

  @doc "Every order on the page, across its order lists."
  def rows(ast, state, build_id) do
    ast
    |> specs()
    |> Enum.flat_map(fn spec -> Enum.map(list(ast, state, build_id, spec.orders), &{spec, &1}) end)
  rescue
    _ -> []
  end

  @doc """
  How many orders are not marked paid, on the lists whose orders carry a
  "paid" field the host ticks (`toggle_paid`). nil when no list does – a page
  that never asks whether an order was paid has nothing to count.
  """
  def unpaid(ast, state, build_id) do
    case Enum.filter(specs(ast), & &1.paid) do
      [] ->
        nil

      specs ->
        specs
        |> Enum.flat_map(fn spec -> Enum.map(list(ast, state, build_id, spec.orders), &{spec, &1}) end)
        |> Enum.count(fn {spec, o} -> Map.get(o, spec.paid) != true and not cancelled?(o) end)
    end
  rescue
    _ -> nil
  end

  # An order the page marked cancelled (`void_order`'s "mark_field") owes
  # nothing.
  defp cancelled?(o), do: Map.get(o, "cancelled") == true or Map.get(o, "status") in ["cancelled", "canceled", "void"]

  @doc """
  The people who ordered, by member key – each order's `customer_token`, else
  its server-stamped `created_by`. What Run it again invites on a shop.
  """
  def buyer_keys(%{id: id, raw_code: raw}) when is_integer(id) do
    with {:ok, %{} = ast} <- Jason.decode(raw || "") do
      state = Sandbox.Store.get_raw(id, "app_state", nil) || Map.get(ast, "state") || %{}

      ast
      |> rows(state, id)
      |> Enum.map(fn {_spec, o} -> to_string(Map.get(o, "customer_token") || Map.get(o, "created_by") || "") end)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  def buyer_keys(_), do: []

  defp list(ast, state, build_id, source) do
    case Map.get(state || %{}, source) do
      [_ | _] = rows ->
        Enum.filter(rows, &is_map/1)

      _ ->
        if is_integer(build_id) and Map.has_key?(Map.merge(Map.get(ast, "collections") || %{}, Map.get(ast, "schemas") || %{}), source),
          do: build_id |> Collections.list(source) |> Enum.filter(&is_map/1),
          else: []
    end
  end
end
