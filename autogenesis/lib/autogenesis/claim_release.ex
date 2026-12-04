defmodule Autogenesis.ClaimRelease do
  @moduledoc """
  UX-AUDIT-5 M1 — SOMEBODY WHO BACKS OUT NO LONGER HOLDS WHAT THEY WERE
  BRINGING.

  A claim counts as taken whenever it has a holder (`Claims.parse_items/3`),
  whatever that person later answered, and leaving cleared the answer and the
  standing "every week" but never the claim. So Priya's "no" left the only
  dessert covered on the bring list, on the desk's "still unclaimed", in the
  day-before roundup and in the brief.

  ## One function, four doors

  `free/3` is called from every act that ends somebody's part in the event
  before it happens:

    * `"no"`      – the one RSVP write path (`BuildChannel.write_rsvp/6`),
                    when the answer saved is a no;
    * `"left"`    – `Memberships.release/3` for an account's own Leave, and a
                    link guest's "Take me off this event" (UX-AUDIT-5 L1);
    * `"removed"` – a host's Remove (`Memberships.release/3` for an account,
                    `BuildChannel.Members` for a link guest).

  ## What it frees, and what it leaves alone

  Only a row that names the person by IDENTITY: the reserved `"member_key"`
  a host's seating stamped, or the field the page's `claims` pointer DECLARES
  as the identity (`holder_key` / `via.who_key`) – read by
  `Claims.member_key_of/3`, the same rule the bring list's `people` uses. A row
  that carries only a typed name is left exactly as it is: matching a name
  back to a person is the guess this platform refuses everywhere (two guests
  called Sam), and freeing somebody else's dessert on that guess is worse than
  leaving one stale line for the host to see.

  The write goes through the DECLARED pointer and nowhere else, with the same
  actions a host's `claim_assign` un-seat runs (`Components.claim_assign_action`
  – a quota fill is deleted, a one-per-row holder is blanked), plus clearing
  the identity field so a freed row stops naming anybody. It runs under the
  build's one writer, with the page's own triggers suppressed: a page rule
  that announces "X gave up the dessert" would tell the room what leaving
  keeps private.

  ## What the host sees

  A desk row with Ask the group, recorded here (`recent/1`) and drawn by
  `EventBrief` while the item is still open. Worded by the owner's rule
  (Sep 19 2026): after a Can't the host already sees the answer, so the row
  may name the person – "Priya can't make it – Dessert is open again". After a
  leave or a removal it never says who or why – "Dessert is open again". No
  push, no email: the host is never NOTIFIED that somebody left.

  ## Cost

  One read of the claim list per answer (the state blob, or the collection
  when the list is one), and a write only when a row actually names the
  person. Never a scan across events.
  """

  alias Autogenesis.{Claims, Sandbox}

  @store_key "claims_freed"
  @triggers ~w(no left removed)
  @keep_days 21
  @keep_entries 12

  @doc """
  Free every claim `member_key` holds on `build`, for `trigger` ("no",
  "left" or "removed"). Returns `{:ok, [item labels freed]}` – `[]` when the
  page declares no claims, nothing names this person, or the event has
  already happened (afterwards the bring list is a record of who brought
  what, not a list of open slots).
  """
  def free(build, member_key, trigger)

  def free(%Sandbox.Build{} = build, member_key, trigger)
      when is_binary(member_key) and member_key != "" and trigger in @triggers do
    with false <- Autogenesis.Memberships.happened?(build),
         ast when is_map(ast) <- AutogenesisWeb.BuildChannel.Support.decode_ast(build),
         [_ | _] = specs <- Claims.specs(ast) |> Enum.reject(&kept_on_no?(ast, &1, trigger)) do
      surfaces = surfaces(ast)

      # DAYS-AND-SLOTS-PLAN §B: every list they took something from – the
      # shifts and the bring list, and a booked appointment slot.
      freed =
        Enum.flat_map(specs, fn spec ->
          {source, name_field, key_field} = target(spec)
          storage = Claims.storage(ast, source)

          # The cheap question first: does any row name this person at all?
          hits =
            Enum.filter(surfaces, fn surface ->
              build.id
              |> read_rows(ast, source, storage, surface)
              |> Enum.any?(&mine?(&1, name_field, key_field, member_key))
            end)

          freed =
            Enum.flat_map(hits, fn surface ->
              release_on(build, ast, spec, storage, surface, member_key)
            end)
            |> Enum.uniq_by(& &1.label)

          if freed != [] do
            Autogenesis.Funnel.track("claims_freed", %{
              build_id: build.id,
              props: %{
                "trigger" => trigger,
                "count" => length(freed),
                "shape" => shape_of(spec),
                "storage" => Atom.to_string(storage)
              }
            })
          end

          freed
        end)

      if freed != [], do: record(build.id, freed, trigger)

      {:ok, Enum.map(freed, & &1.label)}
    else
      _ -> {:ok, []}
    end
  rescue
    # A courtesy to the list, never a reason for the answer or the leave that
    # called it to fail.
    _ -> {:ok, []}
  end

  def free(build_id, member_key, trigger) when is_integer(build_id) do
    case Sandbox.get_build(build_id) do
      %Sandbox.Build{} = build -> free(build, member_key, trigger)
      _ -> {:ok, []}
    end
  end

  def free(_build, _member_key, _trigger), do: {:ok, []}

  # THE HOST'S OPTION (owner, Oct 10 2026): a list whose block says
  # "keep_on_no" keeps what somebody took when they answer Can't – a host
  # who would rather ask them first. Leaving the event or being removed
  # still frees it: nobody is left holding a dessert for an event they are
  # no longer on. Off (free it) by default.
  defp kept_on_no?(ast, spec, "no") do
    ast
    |> Autogenesis.AstRoots.roots()
    |> Enum.any?(&keeps?(&1, "$state." <> spec.source))
  end

  defp kept_on_no?(_ast, _spec, _trigger), do: false

  defp keeps?(%{"keep_on_no" => true, "data_source" => ds}, ds), do: true

  defp keeps?(%{} = node, ds), do: Enum.any?(Map.values(node), &keeps?(&1, ds))
  defp keeps?(list, ds) when is_list(list), do: Enum.any?(list, &keeps?(&1, ds))
  defp keeps?(_, _), do: false

  @doc """
  A SEAT FOR EVERY HEAD, KEPT IN STEP (WALKS-37-40-PLAN §2). Marta took a
  seat alone and then said she is bringing Joe: her fill still held one
  seat, so Joe had none and the table looked roomier than it was. On a list
  whose fills carry a count (`via.qty`), every fill naming `member_key` by
  identity is set to `party` – the same identity rule `free/3` uses, never a
  name. A table it now overfills shows over (5/4) for the host to move
  somebody; nobody is unseated by a +1. Returns `:ok` whatever happened.
  """
  def resize(build, member_key, party)

  def resize(%Sandbox.Build{} = build, member_key, party)
      when is_binary(member_key) and member_key != "" and is_integer(party) and party > 0 do
    with false <- Autogenesis.Memberships.happened?(build),
         ast when is_map(ast) <- AutogenesisWeb.BuildChannel.Support.decode_ast(build),
         [_ | _] = specs <- Enum.filter(Claims.specs(ast), &match?(%{via: %{qty: q}} when is_binary(q), &1)) do
      for spec <- specs, surface <- surfaces(ast) do
        resize_on(build, ast, spec, Claims.storage(ast, spec.via.source), surface, member_key, party)
      end

      :ok
    else
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  def resize(_build, _member_key, _party), do: :ok

  defp resize_on(build, ast, %{via: via} = spec, storage, surface, member_key, party) do
    {_source, name_field, key_field} = target(spec)

    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "is_host" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "claim_resize",
      "ast" => ast,
      "local_state" => %{},
      "surface" => surface
    }

    result =
      Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
        current =
          if map_size(stored) > 0,
            do: stored,
            else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

        rows =
          case storage do
            :collection -> Autogenesis.Collections.list(build.id, via.source, surface)
            :state -> state_rows(current, via.source)
          end

        steps =
          for row <- rows,
              mine?(row, name_field, key_field, member_key),
              Map.get(row, via.qty) != party,
              id = Map.get(row, "id"),
              is_binary(id) or is_integer(id) do
            case storage do
              :collection ->
                %{"type" => "collection_set_field", "collection" => via.source, "match_key" => "id", "match_value" => id, "field" => via.qty, "value" => party}

              :state ->
                %{"type" => "array_set_field", "target" => via.source, "match_key" => "id", "match_value" => id, "field" => via.qty, "value" => party}
            end
          end

        if steps == [] do
          {current, :none}
        else
          {ns, _effects} = Autogenesis.ActionExecutor.execute(%{"type" => "sequence", "steps" => steps}, current, context)
          {ns, {:resized, ns}}
        end
      end)

    case result do
      {:ok, {:resized, ns}} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, surface, ns})
        Autogenesis.Funnel.track("claims_resized", %{build_id: build.id, props: %{"party" => party, "storage" => Atom.to_string(storage)}})

      _ ->
        :ok
    end
  end

  defp shape_of(%{via: %{}}), do: "quota"
  defp shape_of(%{board: true}), do: "board"
  defp shape_of(_), do: "holder"

  # The list a write addresses and the two fields that say who: the fills on
  # a quota list, the rows themselves on a one-per-row list.
  defp target(%{via: %{} = via}), do: {via.source, via.who, Map.get(via, :who_key)}
  defp target(spec), do: {spec.source, spec.holder, Map.get(spec, :holder_key)}

  # A runtime state row per surface; the external one only exists once the
  # event has been forked for link viewers.
  defp surfaces(ast) do
    if Autogenesis.Audiences.forked?(ast, "external"), do: ["internal", "external"], else: ["internal"]
  end

  defp read_rows(build_id, ast, source, :collection, surface) do
    Autogenesis.Collections.list(build_id, source, surface)
  rescue
    _ -> state_rows(stored_state(build_id, ast, surface), source)
  end

  defp read_rows(build_id, ast, source, :state, surface),
    do: state_rows(stored_state(build_id, ast, surface), source)

  defp stored_state(build_id, ast, surface) do
    key = if surface == "internal", do: "app_state", else: "app_state:#{surface}"

    case Sandbox.Store.get_raw(build_id, key, nil) do
      %{} = s when map_size(s) > 0 -> s
      _ -> AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))
    end
  end

  defp state_rows(state, source) do
    case Map.get(state, source) do
      l when is_list(l) -> Enum.filter(l, &is_map/1)
      _ -> []
    end
  end

  defp mine?(row, name_field, key_field, member_key),
    do: Claims.member_key_of(row, name_field, key_field) == member_key

  # Under the build's one writer: re-read the rows from what is stored NOW,
  # free this person's, broadcast. Returns [%{label, name}] for what it freed.
  defp release_on(build, ast, spec, storage, surface, member_key) do
    {source, name_field, key_field} = target(spec)

    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "is_host" => true,
      "automation" => true,
      # A page rule that says "X gave up the dessert" out loud would tell the
      # room what leaving keeps private.
      "suppress_triggers" => true,
      "source" => "claim_release",
      "ast" => ast,
      "local_state" => %{},
      "surface" => surface
    }

    result =
      Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
        current =
          if map_size(stored) > 0,
            do: stored,
            else: AutogenesisWeb.BuildChannel.Support.stringify_keys(Map.get(ast, "state", %{}))

        rows =
          case storage do
            :collection -> Autogenesis.Collections.list(build.id, source, surface)
            :state -> state_rows(current, source)
          end

        matched = Enum.filter(rows, &mine?(&1, name_field, key_field, member_key))

        if matched == [] do
          {current, {:none, []}}
        else
          action = %{"type" => "sequence", "steps" => Enum.flat_map(matched, &steps(spec, ast, build.id, storage, &1, key_field))}
          {ns, _effects} = Autogenesis.ActionExecutor.execute(action, current, context)
          {ns, {:freed, ns, Enum.map(matched, &freed_entry(spec, ast, build.id, current, &1, name_field))}}
        end
      end)

    case result do
      {:ok, {:freed, ns, freed}} ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, surface, ns})
        Enum.reject(freed, &(&1.label == ""))

      _ ->
        []
    end
  end

  # QUOTA: the fill goes – by its id through the same action a host's un-seat
  # runs, or, for a fill with no id, by the identity field that named them.
  defp steps(%{via: %{}} = spec, ast, build_id, storage, fill, key_field) do
    case Map.get(fill, "id") do
      id when is_binary(id) or is_integer(id) ->
        [AutogenesisWeb.BuildChannel.Components.claim_assign_action(spec, ast, build_id, nil, "", nil, nil, to_string(id))]

      _ ->
        {field, value} = addressing(fill, key_field)

        case storage do
          :collection -> [%{"type" => "collection_delete", "collection" => spec.via.source, "match" => %{field => value}}]
          :state -> [%{"type" => "array_remove", "target" => spec.via.source, "match" => %{field => value}}]
        end
    end
  end

  # ONE-PER-ROW: the holder is blanked (the un-seat's own write when the row
  # has an id), and so is every field that still says who – the identity
  # field, the stamp, the legacy "claimed" flag – so a freed row names nobody.
  defp steps(spec, ast, build_id, storage, row, key_field) do
    {match_key, match_value} =
      case Map.get(row, "id") do
        id when is_binary(id) or is_integer(id) -> {"id", id}
        _ -> addressing(row, key_field)
      end

    set = fn field, value ->
      case storage do
        :collection ->
          %{"type" => "collection_set_field", "collection" => spec.source, "match_key" => match_key, "match_value" => match_value, "field" => field, "value" => value}

        :state ->
          %{"type" => "array_set_field", "target" => spec.source, "match_key" => match_key, "match_value" => match_value, "field" => field, "value" => value}
      end
    end

    holder =
      if match_key == "id",
        do: AutogenesisWeb.BuildChannel.Components.claim_assign_action(spec, ast, build_id, nil, to_string(match_value), nil, nil, nil),
        else: set.(spec.holder, "")

    # The field the row was ADDRESSED by is cleared last, so the steps before
    # it still find the row.
    extra =
      [
        if(Map.has_key?(row, "claimed"), do: set.("claimed", false)),
        # An appointment board's slot is open again (DAYS-AND-SLOTS-PLAN §B8).
        if(is_binary(Map.get(spec, :available)) and Map.has_key?(row, spec.available), do: set.(spec.available, true)),
        if(Map.has_key?(row, "member_key") and match_key != "member_key", do: set.("member_key", "")),
        if(is_binary(key_field) and key_field != spec.holder and key_field != match_key, do: set.(key_field, "")),
        if(match_key != "id", do: set.(match_key, ""))
      ]
      |> Enum.reject(&is_nil/1)

    [holder | extra]
  end

  # Which field named them, for a row with no id to address it by.
  defp addressing(row, key_field) do
    stamped = Map.get(row, "member_key")

    if text(stamped) != "",
      do: {"member_key", stamped},
      else: {key_field, Map.get(row, key_field)}
  end

  defp freed_entry(%{via: %{} = via} = spec, ast, build_id, state, fill, name_field) do
    key = text(Map.get(fill, via.key))

    label =
      ast
      |> Claims.item_rows(build_id, state)
      |> Enum.find_value("", fn r -> if is_map(r) and text(Map.get(r, via.match)) == key, do: Claims.label_text(Map.get(r, spec.item)) end)

    %{label: label, name: text(Map.get(fill, name_field))}
  end

  defp freed_entry(spec, _ast, _build_id, _state, row, name_field),
    do: %{label: Claims.label_text(Map.get(row, spec.item)), name: text(Map.get(row, name_field))}

  # ── the desk's record ──────────────────────────────────────────────────────

  # One entry per act. The name is kept for a Can't only: after a leave or a
  # removal nothing here says who, so nothing downstream can.
  defp record(build_id, freed, trigger) do
    name =
      if trigger == "no",
        do: Enum.find_value(freed, fn f -> if f.name != "", do: f.name end)

    entry = %{
      "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "trigger" => trigger,
      "items" => freed |> Enum.map(& &1.label) |> Enum.uniq(),
      "name" => name
    }

    entries = [entry | recent(build_id)] |> Enum.take(@keep_entries)
    Sandbox.Store.put_quiet(build_id, @store_key, %{"entries" => entries})
    :ok
  rescue
    _ -> :ok
  end

  @doc "The recorded frees for a build, newest first, within the last three weeks."
  def recent(build_id) when is_integer(build_id) do
    cutoff = DateTime.add(DateTime.utc_now(), -@keep_days * 86_400, :second)

    case Sandbox.Store.get_raw(build_id, @store_key, nil) do
      %{"entries" => l} when is_list(l) ->
        Enum.filter(l, fn e ->
          is_map(e) and
            case DateTime.from_iso8601(to_string(e["at"])) do
              {:ok, at, _} -> DateTime.compare(at, cutoff) == :gt
              _ -> false
            end
        end)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  def recent(_), do: []

  @doc """
  Pure: the desk rows for the recorded frees whose items are STILL open.
  `open` is the set of open item labels (the brief's `unclaimed` names). An
  entry whose items have all been taken again says nothing. Returns
  `[%{id, title, detail, items}]` – `EventBrief` wraps each as a row with
  Ask the group.
  """
  def desk_rows(entries, open) when is_list(entries) do
    open = MapSet.new(open)

    entries
    |> Enum.flat_map(fn e ->
      items = e |> Map.get("items", []) |> List.wrap() |> Enum.filter(&MapSet.member?(open, &1))

      if items == [] do
        []
      else
        [%{id: "freed:" <> Enum.join(items, "|"), title: title(e, items), detail: detail(items), items: items}]
      end
    end)
    |> Enum.uniq_by(& &1.id)
  end

  def desk_rows(_, _), do: []

  @doc """
  The owner's wording (Sep 19 2026). A Can't may name the person; a leave or
  a removal never says who or why.
  """
  def title(%{"trigger" => "no", "name" => name}, items) when is_binary(name) and name != "",
    do: "#{name} can't make it – #{open_again(items)}"

  def title(_entry, items), do: capitalize(open_again(items))

  defp open_again([one]), do: "#{one} is open again"
  defp open_again([a, b]), do: "#{a} and #{b} are open again"
  defp open_again([a | rest]), do: "#{a} and #{length(rest)} more are open again"

  # Words for any list – a dish, a shift, a chair at a table: a freed seat
  # read "someone can bring it" (sixteenth walk, Journey 72).
  defp detail([_]), do: "Ask the group if someone wants it"
  defp detail(_), do: "Ask the group if someone wants them"

  defp capitalize(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp capitalize(s), do: s

  defp text(nil), do: ""
  defp text(s) when is_binary(s), do: String.trim(s)
  defp text(other), do: to_string(other)
end
