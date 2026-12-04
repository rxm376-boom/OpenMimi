defmodule Autogenesis.PaidBack do
  @moduledoc """
  UX-AUDIT-6 M3 — WHO IS OWED MONEY WHEN PLANS CHANGE.

  Mimi does not take payments (owner, Sep 19 2026); the host's Paid tick
  (`Rsvps.set_paid/3`) is the only record there is. It was hidden or deleted
  at exactly the moment it matters: a Can't from somebody who paid dropped
  them off the paid count, clearing an answer or being taken off deleted the
  answer row and the tick with it, and a called-off event told the host
  nothing about the twelve transfers to reverse.

  So the tick OUTLIVES the answer:

    * a row that still exists keeps `paid_at` whatever its answer becomes, and
      is OWED when it is no longer a going, let-in answer – or when the event
      is called off, when everybody who paid is;
    * a row about to be DELETED (the guest cleared their answer, a host took
      them off, or they left and CHOSE to tell the host) is first copied here
      (`keep/3`), because the deletion is not the host's to lose;
    * the host ticks "Paid back" per person (`mark/3`), and the desk's row for
      them goes (`EventBrief`, one row each, most recent first).

  LEAVING STAYS PRIVATE (owner, Sep 19 2026). A silent leave keeps nothing
  here: the guest who paid is asked, in the leave dialog, whether to let the
  host know so they can be paid back – only a yes calls `keep/3`.

  One Store row per event, `"paid_back"`:
  `%{"owed" => %{key => %{"name", "why", "at"}}, "back" => [key]}`.
  """

  alias Autogenesis.{Rsvps, Sandbox}

  @key "paid_back"
  @whys ~w(cleared removed left)

  defp read(build_id) do
    case Sandbox.Store.get_raw(build_id, @key, nil) do
      %{} = m -> %{"owed" => Map.get(m, "owed") || %{}, "back" => List.wrap(Map.get(m, "back"))}
      _ -> %{"owed" => %{}, "back" => []}
    end
  rescue
    _ -> %{"owed" => %{}, "back" => []}
  end

  defp write(build_id, row), do: Sandbox.Store.put_quiet(build_id, @key, row)

  @doc """
  Before an answer row that carries a Paid tick is deleted: keep who it was.
  `why` is `cleared | removed | left`. A no-op for an unticked row, an event
  without a price, or somebody already paid back.
  """
  def keep(build, member_key, why) when why in @whys and is_binary(member_key) do
    with true <- Rsvps.priced?(build),
         %{paid_at: %DateTime{}} <- Rsvps.get(build.id, member_key) do
      row = read(build.id)

      unless member_key in row["back"] do
        entry = %{"name" => name_of(build.id, member_key), "why" => why, "at" => DateTime.to_iso8601(DateTime.utc_now())}
        write(build.id, put_in(row, ["owed", member_key], entry))
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  def keep(_, _, _), do: :ok

  @doc "The host ticked (or unticked) \"Paid back\" for this person."
  def mark(build_id, member_key, back?) when is_integer(build_id) and is_binary(member_key) and is_boolean(back?) do
    row = read(build_id)
    back = List.delete(row["back"], member_key)
    back = if back?, do: [member_key | back], else: back
    write(build_id, Map.put(row, "back", back))
    :ok
  end

  @doc """
  Unticking Paid starts over: nobody is owed money they never paid, and a
  later tick is a new payment.
  """
  def forget(build_id, member_key) when is_integer(build_id) and is_binary(member_key) do
    row = read(build_id)
    write(build_id, %{"owed" => Map.delete(row["owed"], member_key), "back" => List.delete(row["back"], member_key)})
    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Who is owed money back right now, newest first:
  `[%{"key", "name", "why"}]` where `why` is `maybe | no | declined |
  called_off | no_room | cleared | removed | left`. `rows` is the answer set the caller
  already holds (the brief reads it once). `[]` on an event without a price.
  """
  def owed(build, rows \\ nil)

  def owed(%{id: id} = build, rows) when is_integer(id) do
    if Rsvps.priced?(build) do
      rows = rows || Rsvps.list(id)
      ledger = read(id)
      back = MapSet.new(ledger["back"])
      off? = not is_nil(Map.get(build, :cancelled_at))
      live = rows |> Enum.filter(&((Map.get(&1, :item_key) || "") == "")) |> Map.new(&{to_string(&1.member_key), &1})
      # WALK-LOG Journey 32: paid, still waiting, and the room is full – the
      # chip-in arrived after the last seat went. Owed it back unless the
      # host raises the spots.
      full? = Rsvps.full?(build, Rsvps.counts(Map.values(live)), 1, 0)

      from_rows =
        live
        |> Map.values()
        |> Enum.filter(&(not is_nil(Map.get(&1, :paid_at)) and not MapSet.member?(back, to_string(&1.member_key))))
        |> Enum.flat_map(fn r ->
          cond do
            off? -> [{r, "called_off"}]
            Map.get(r, :approval) == "declined" -> [{r, "declined"}]
            r.status in ["maybe", "no"] -> [{r, r.status}]
            r.status == "going" and Map.get(r, :approval) == "pending" and full? -> [{r, "no_room"}]
            true -> []
          end
        end)

      names = Rsvps.member_names(id, Enum.map(from_rows, fn {r, _} -> to_string(r.member_key) end))

      kept =
        ledger["owed"]
        # Back on the list with a live row: that row speaks for them now.
        |> Enum.reject(fn {k, _} -> Map.has_key?(live, k) or MapSet.member?(back, k) end)
        |> Enum.map(fn {k, e} -> {e["at"] || "", %{"key" => k, "name" => e["name"] || "Someone", "why" => e["why"]}} end)

      (Enum.map(from_rows, fn {r, why} ->
         at = r |> Map.get(:updated_at) |> then(&if(&1, do: to_string(&1), else: ""))
         key = to_string(r.member_key)
         {at, %{"key" => key, "name" => Map.get(names, key) || participant_name(id, key) || "Someone", "why" => why}}
       end) ++ kept)
      |> Enum.sort_by(&elem(&1, 0), :desc)
      |> Enum.map(&elem(&1, 1))
    else
      []
    end
  rescue
    _ -> []
  end

  def owed(_, _), do: []

  @doc "The event's price per head, as a person reads it (\"$40\"), or nil."
  def price(build) do
    case Map.get(build, :cost_per_person) do
      %Decimal{} = d -> Autogenesis.Money.format(Decimal.to_float(d) |> tidy(), Map.get(build, :cost_currency))
      n when is_number(n) -> Autogenesis.Money.format(tidy(n), Map.get(build, :cost_currency))
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp tidy(n) when is_float(n), do: if(n == Float.round(n), do: trunc(n), else: n)
  defp tidy(n), do: n

  @doc """
  After a call-off: the people who paid (and are not paid back yet) hear one
  more line, in the host's words ("announce.cancel.paid"). A separate short
  message rather than a clause inside the notice, so everybody else's notice
  is unchanged and the words stay the host's to edit.
  """
  def tell_called_off(build) do
    keys = build |> owed() |> Enum.map(& &1["key"])

    if keys != [] do
      text =
        Autogenesis.Words.text(build, "announce.cancel.paid", %{
          "title" => Map.get(build, :title) || "the event",
          "host" => Autogenesis.Attribution.host_name(build),
          "amount" => price(build)
        })

      # Part of the call-off, so it reaches a guest who muted the chatter –
      # through Announce, the one place allowed to say so.
      Autogenesis.Announce.tell_part_of_cancel(build, keys, text)

      Autogenesis.Funnel.track("paid_back_told", %{
        user_id: Map.get(build, :owner_id),
        build_id: Map.get(build, :id),
        props: %{"people" => length(keys)}
      })
    end

    :ok
  rescue
    _ -> :ok
  end

  defp name_of(build_id, key) do
    Map.get(Rsvps.member_names(build_id, [key]), key) || participant_name(build_id, key) || "Someone"
  rescue
    _ -> "Someone"
  end

  defp participant_name(build_id, key) do
    case Autogenesis.Participants.get(build_id, key) do
      %{name: n} when is_binary(n) and n != "" -> n
      _ -> nil
    end
  rescue
    _ -> nil
  end
end
