defmodule Autogenesis.DatePollValidator do
  @moduledoc """
  Checks every `DatePoll` node — the platform-backed component a `tbd` page
  leads with, and one of only three bridges from page interaction to a
  platform lifecycle field (the others being AvailabilityGrid's `slot_lock`
  and the poll pointer's `poll_lock`).

  A DATE POLL THE HOST CANNOT ADD A DATE TO IS A POLL THAT CANNOT BE SETTLED.
  Exactly the argument `PollValidator.lock_errors/2` already makes about
  `"settles":"place"`, one component along. The platform DRAWS DatePoll and
  hangs the vote and the owner's lock-in under it, but it has no built-in
  "add a date" — the doctrine says so outright and tells the builder to
  author one (a DatePicker into `$local` plus an owner-gated `array_push`).
  When the builder skips it the page still validates, still renders and still
  votes, and the host is welded to whatever candidate days the model guessed:
  `options` binds a plain `$state` array, so there is no Edit Mode CRUD to
  fall back on and no channel event that reaches it. `reunion.json` shipped in
  exactly that state — four model-chosen dates and no fifth ever.

  The second rule is narrower and about the same failure at zero: the
  renderer returns `SizedBox.shrink()` for a DatePoll with no parseable
  candidates and no declared `empty`, so a page that seeds the array empty on
  purpose — which the doctrine permits — renders literally nothing where its
  most important block should be. Blank, not broken, which is the shape of
  defect this codebase keeps paying for.

  Both are structurally checkable, so they are checked rather than hoped for
  in prose. What is NOT checked here is whether a `tbd` build has a DatePoll
  at all: no validator receives the build row, so that check lives where the
  lifecycle is already in hand (`AI.finalize_ast/2`).
  """

  # Types that can put a candidate INTO the array. A page that can only
  # remove dates still cannot add one, which is the whole complaint.
  @adders ~w(array_push array_add array_upsert array_toggle_item update_state)

  def validate(%{} = ast) do
    case ast |> collect([]) |> Enum.flat_map(&check(&1, ast)) do
      [] -> :ok
      errors -> {:error, Enum.uniq(errors)}
    end
  end

  def validate(_), do: :ok

  defp collect(node, acc) when is_map(node) do
    acc = if Map.get(node, "type") == "DatePoll", do: [node | acc], else: acc
    Enum.reduce(node, acc, fn {_k, v}, a -> collect(v, a) end)
  end

  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_, acc), do: acc

  defp check(node, ast) do
    case Map.get(node, "options") do
      opts when is_list(opts) ->
        [
          ~s|DatePoll: "options" is an inline list, so nobody can ever add a date to it. | <>
            ~s|Seed the candidates into a top-level state array and bind it | <>
            ~s|("options":"$state.candidate_dates"), then give the owner a DatePicker | <>
            ~s|into $local plus an owner_only array_push onto that key.|
        ]

      "$state." <> path when is_binary(path) and path != "" ->
        key = String.split(path, ".") |> hd()
        seeded = get_in(ast, ["state", key])

        # CRUD-PLAN §4D: a candidate list bound to a BARE state key gets the
        # platform's host editor (HostEditors / `host_list_op`) — hosts add
        # and remove dates on the normal page with nothing authored. Only a
        # nested path or a derived key, which that editor refuses, still needs
        # a page-authored add.
        platform_editable? =
          not String.contains?(path, ".") and
            not Map.has_key?(Map.get(ast, "derived_keys") || %{}, key)

        if(platform_editable?, do: [], else: add_errors(key, ast)) ++
          empty_errors(node, key, seeded) ++
          shape_errors(key, seeded)

      _ ->
        []
    end
  end

  defp add_errors(key, ast) do
    if adds_to?(Map.get(ast, "actions"), key) do
      []
    else
      [
        ~s|DatePoll: nothing on this page adds a date to "#{key}", so the host is | <>
          ~s|stuck with the candidates you seeded — the component has no built-in | <>
          ~s|"add a date" and a plain $state array has no edit surface. Add an | <>
          ~s|owner-gated control: a DatePicker bound to $local.new_date, a Button | <>
          ~s|firing an action {"type":"array_push","target":"#{key}",| <>
          ~s|"value_source":"$local.new_date","clear_bind":"$local.new_date",| <>
          ~s|"owner_only":true}, and a remove beside it.|
      ]
    end
  end

  # A DatePoll with no candidates and no declared `empty` renders NOTHING —
  # not an empty state, not a header, not the owner's controls.
  defp empty_errors(node, key, seeded) do
    if seeded in [[], nil] and not is_map(Map.get(node, "empty")) do
      [
        ~s|DatePoll: "#{key}" is seeded empty and the node declares no "empty", | <>
          ~s|so the poll renders as nothing at all until somebody adds a date. | <>
          ~s|Give it {"empty":{"icon":"calendar","title":"No dates yet",| <>
          ~s|"subtitle":"Add a few and let everyone vote."}}.|
      ]
    else
      []
    end
  end

  # MULTIDAY-PLAN §5: every seeded candidate is one of the forms the platform
  # can vote on and lock in — an ISO day or an ISO first/last range — read
  # through `ComponentReference.date_poll_option/1`, the same table the prompt
  # line is built from. The renderer skips a candidate it cannot read, so a
  # "Oct 3rd" or a 70-day range would otherwise be a row that silently never
  # appears, and the channel would refuse a vote on it anyway.
  defp shape_errors(key, seeded) when is_list(seeded) do
    forms =
      Autogenesis.ComponentReference.date_poll_option_forms()
      |> Enum.map_join(" or ", fn {_kind, form} -> ~s("#{form}") end)

    seeded
    |> Enum.flat_map(fn
      # A relative token ("$today+7d") is resolved into a day when the page is
      # seeded, so it is not this check's to read.
      "$" <> _ ->
        []

      v when is_binary(v) ->
        case Autogenesis.ComponentReference.date_poll_option(v) do
          {:ok, _} -> []
          {:error, why} -> [~s|DatePoll: "#{key}" seeds #{inspect(v)} – #{why} Each candidate is #{forms}.|]
        end

      v ->
        [~s|DatePoll: "#{key}" seeds #{inspect(v)} – each candidate is a string, #{forms}.|]
    end)
  end

  defp shape_errors(_key, _seeded), do: []

  defp adds_to?(actions, key) when is_map(actions) do
    Enum.any?(actions, fn {_id, action} -> writes?(action, key) end)
  end

  defp adds_to?(_, _), do: false

  defp writes?(node, key) when is_map(node) do
    hit? =
      Map.get(node, "type") in @adders and
        Map.get(node, "target") in [key, "$state." <> key]

    hit? or Enum.any?(node, fn {_k, v} -> writes?(v, key) end)
  end

  defp writes?(list, key) when is_list(list), do: Enum.any?(list, &writes?(&1, key))
  defp writes?(_, _), do: false
end
