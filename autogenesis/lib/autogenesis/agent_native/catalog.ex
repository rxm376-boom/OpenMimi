defmodule Autogenesis.AgentNative.Catalog.Source do
  @moduledoc false

  # Read declarations at compile time. Releases need neither source files nor
  # arbitrary code evaluation. Public channel events remain the source of truth.
  def read(path) do
    ast = path |> File.read!() |> Code.string_to_quoted!()

    {_, entries} =
      Macro.prewalk(ast, %{}, fn
        {:def, _, [head, [do: body]]} = node, acc ->
          {call, guards} =
            case head do
              {:when, _, [call, guard]} -> {call, guard}
              _ -> {head, nil}
            end

          case call do
            {:handle_in, _, [event, pattern, _socket]} ->
              names = if is_binary(event), do: [event], else: alternatives(guards, event)
              fields = fields(pattern, body)

              {node,
               Enum.reduce(
                 names,
                 acc,
                 &Map.update(&2, &1, fields, fn existing -> Enum.uniq(existing ++ fields) end)
               )}

            _ ->
              {node, acc}
          end

        node, acc ->
          {node, acc}
      end)

    Map.new(entries, fn {k, v} -> {k, Enum.sort(v)} end)
  end

  defp alternatives(guards, {var, _, _}) do
    {_, values} =
      Macro.prewalk(guards, [], fn
        {:in, _, [{^var, _, _}, list]} = n, a when is_list(list) ->
          {n, Enum.filter(list, &is_binary/1) ++ a}

        {:in, _, [{^var, _, _}, {:sigil_w, _, [{:<<>>, _, [s]}, []]}]} = n, a ->
          {n, String.split(s) ++ a}

        n, a ->
          {n, a}
      end)

    values
  end

  defp alternatives(_, _), do: []

  defp fields(pattern, body) do
    {_, fields} =
      Macro.prewalk(pattern, [], fn
        {:%{}, _, pairs} = n, a -> {n, for({key, _} <- pairs, is_binary(key), do: key) ++ a}
        n, a -> {n, a}
      end)

    {_, fields} =
      Macro.prewalk(body, fields, fn
        {{:., _, [_module, :get]}, _, [{:params, _, _}, key | _]} = n, a when is_binary(key) ->
          {n, [key | a]}

        n, a ->
          {n, a}
      end)

    Enum.uniq(fields)
  end
end

defmodule Autogenesis.AgentNative.Catalog do
  @moduledoc false
  alias Autogenesis.AgentNative.Catalog.Source
  @user Path.expand("../../autogenesis_web/channels/user_channel.ex", __DIR__)
  @event Path.expand("../../autogenesis_web/channels/build_channel.ex", __DIR__)
  @external_resource @user
  @external_resource @event
  @entries %{"account" => Source.read(@user), "event" => Source.read(@event)}

  # Device binding, credential changes and checkout confirmation stay in their
  # native authentication or payment flow. The guest visual preview mounts a
  # throwaway viewer and belongs in the browser.
  @direct ~w(absorb_guest change_password delete_account register_push_token claim_participant cohost_sign_in request_rejoin_code request_rejoin_by_email pay_member_intent)

  def mode(op) when op in @direct, do: "direct_sign_in_or_checkout"
  def mode("guest_preview"), do: "native_browser_preview"
  def mode(_), do: "mcp"

  def runnable?(channel, op),
    do: Map.has_key?(Map.fetch!(@entries, channel), op) and mode(op) == "mcp"

  def list(args) do
    channel = args["channel"]
    query = String.downcase(args["search"] || "")
    offset = args["offset"] || 0
    limit = args["limit"] || 20

    matches =
      for {name, fields} <- Map.fetch!(@entries, channel), String.contains?(name, query) do
        %{"operation" => name, "argument_hints" => fields, "transport" => mode(name)}
      end
      |> Enum.sort_by(& &1["operation"])

    %{
      "operations" => Enum.slice(matches, offset, limit),
      "total" => length(matches),
      "next_offset" => if(offset + limit < length(matches), do: offset + limit)
    }
  end
end
