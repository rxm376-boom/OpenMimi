defmodule Autogenesis.GuestList do
  @moduledoc """
  UX-AUDIT M6 — THE GUEST LIST, AS A FILE THE HOST CAN HAND ON.

  A host could see every answer, plus-one, dietary and access need, ride and
  question on screen, and could get none of it out. The people this platform
  is for — a restaurant owner, a teacher, a volunteer coordinator — hand a
  headcount and an allergy list to a caterer, a list to a venue, and a door
  list to whoever checks people in. So: one CSV, the host's, built from the
  platform's own records (never the page's), with a column per question the
  event asked.

  HOSTS ONLY, and it carries what a host already sees: a guest's email only
  for a guest who came by the link (an account's address is not the host's to
  export — the roster never showed it), and needs because the host's own list
  shows them.

  Spreadsheet-safe through `CollectionOps.build_csv/2`, which already guards
  a cell that starts with `=` from running as a formula.
  """

  alias Autogenesis.{Asks, CheckIns, Needs, Participants, RsvpDays, Rsvps}
  alias Autogenesis.ActionExecutor.CollectionOps

  @answers %{"going" => "Going", "maybe" => "Maybe", "no" => "Can't make it"}

  @doc "`{filename, csv}` for this event's answers, newest answer last."
  def csv(build, ast \\ %{}) do
    rows = Rsvps.list(build.id)
    keys = Enum.map(rows, &to_string(&1.member_key))
    guests = participants(build.id)
    # Accounts by the name they sign with; a guest with no account by the name
    # they gave (`member_names/2` reads accounts only).
    names = Map.merge(Rsvps.member_names(build.id, keys), Map.new(guests, fn {k, p} -> {k, p.name} end))
    # UX-AUDIT-4 M2: an address that bounced says so, or the list handed to
    # whoever follows up carries a dead address as if it worked. Somebody the
    # host added by name (M4) is on the list like anyone else: their row is a
    # guest record with the host's answer, named by what the host typed.
    emails =
      for {k, %{email: e} = p} <- guests, is_binary(e) and e != "", into: %{} do
        {k, if(Autogenesis.Sandbox.Participant.bounced?(p), do: e <> " (bounced)", else: e)}
      end
    here = build.id |> CheckIns.keys() |> MapSet.new(&to_string/1)
    back = build |> Autogenesis.PaidBack.owed(rows) |> MapSet.new(& &1["key"])
    questions = ast |> Asks.questions() |> Asks.visible()
    priced? = Rsvps.priced?(build)
    # MULTIDAY-PLAN §4: which days each going guest is coming, on a
    # several-day event whose RSVP asks – the caterer's and the venue's
    # question as much as the host's.
    days? = RsvpDays.asked?(build, ast || %{})

    cols =
      [
        {"name", "Name"},
        {"answer", "Answer"},
        {"party", "Party size"}
      ] ++
        if(days?, do: [{"days", "Days"}], else: []) ++
        [
          {"guests", "Bringing"},
          {"email", "Email"},
          {"dietary", "Dietary"},
          {"access", "Access"},
          {"needs_note", "Needs – note"},
          {"transport", "Getting there"}
        ] ++
        Enum.map(questions, &{"ask:" <> &1["key"], &1["label"]}) ++
        [{"note", "Note"}] ++
        # UX-AUDIT-3 M7: who the host ticked as paid, on an event with a price.
        if(priced?, do: [{"paid", "Paid"}], else: []) ++
        [{"checked_in", "Checked in"}]

    data =
      Enum.map(rows, fn r ->
        key = to_string(r.member_key)
        needs = Needs.normalize(r.needs || %{})
        answers = r.answers || %{}

        base = %{
          "name" => Map.get(names, key) || "Guest",
          "answer" => answer(r),
          "party" => if(r.status == "going", do: 1 + (r.plus_ones || 0), else: 0),
          "days" => if(days?, do: RsvpDays.cell(build, r), else: ""),
          "guests" => guest_names(r.guests),
          "email" => Map.get(emails, key),
          "dietary" => needs |> Map.get("dietary", []) |> Enum.map_join(", ", &Needs.label/1),
          "access" => needs |> Map.get("access", []) |> Enum.map_join(", ", &Needs.label/1),
          "needs_note" => Map.get(needs, "note"),
          "transport" => humanize(Map.get(r, :transport)),
          "note" => r.note,
          # UX-AUDIT-6 M3: a tick outlives the answer – somebody who paid and
          # then couldn't come is exactly who the host needs to find here.
          "paid" => paid_cell(r, back),
          "checked_in" => if(MapSet.member?(here, key), do: "Yes", else: "")
        }

        Enum.reduce(questions, base, fn q, acc -> Map.put(acc, "ask:" <> q["key"], answer_cell(Map.get(answers, q["key"]))) end)
      end)

    # UX-AUDIT-8 L1 – AND THE PEOPLE WHO HAVE NOT ANSWERED. The file was built
    # from `Rsvps.list/1`, which is one row per person who ANSWERED, so
    # everybody still outstanding had no row and the file never said so. For a
    # caterer and a venue that is right – they want the headcount. For the
    # third job in the moduledoc, the DOOR LIST, and for "who did I invite", it
    # was quietly wrong: the host handed over a list with the missing people
    # missing.
    #
    # They go on the end, after the answers, with "Hasn't answered" in the one
    # column that matters and every other cell blank – there is nothing else
    # to know about them yet. Same population as the desk's own count and the
    # Nudge (`Rsvps.outstanding_people/2`), so a host who reads "6 haven't
    # answered" finds six rows here.
    outstanding =
      build
      |> Rsvps.outstanding_people(keys)
      |> Enum.map(fn p ->
        cols
        |> Map.new(fn {k, _} -> {k, ""} end)
        # `emails` is already keyed by token over `Participants.list/1`, which
        # is where an unopened invitation lives - so the address the host
        # invited them at comes for free, in the column it belongs in.
        |> Map.merge(%{"name" => p.name, "answer" => "Hasn't answered", "party" => "", "email" => Map.get(emails, p.key)})
      end)

    {filename(build), CollectionOps.build_csv(data ++ outstanding, cols)}
  end

  defp paid_cell(%{paid_at: nil}, _owed), do: ""
  defp paid_cell(r, owed), do: if(MapSet.member?(owed, to_string(r.member_key)), do: "Yes – to pay back", else: "Yes")

  defp answer(%{status: s, approval: "pending"}) when s in ["going", "maybe"], do: "#{@answers[s]} (waiting for you)"
  defp answer(%{status: s}), do: Map.get(@answers, s, to_string(s))

  defp answer_cell(true), do: "Yes"
  defp answer_cell(false), do: "No"
  defp answer_cell(nil), do: ""
  defp answer_cell(v) when is_list(v), do: Enum.join(v, ", ")
  defp answer_cell(v), do: to_string(v)

  # The people someone is bringing, by name (GUESTS §1 stores `%{"name" => …}`).
  defp guest_names(list) when is_list(list) do
    list
    |> Enum.map(fn
      %{} = g -> g["name"] || g[:name]
      g when is_binary(g) -> g
      _ -> nil
    end)
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.join(", ")
  end

  defp guest_names(_), do: ""

  defp humanize(nil), do: ""
  defp humanize(""), do: ""
  defp humanize(s), do: s |> to_string() |> String.replace("_", " ") |> String.capitalize()

  defp participants(build_id) do
    build_id
    |> Participants.list()
    |> Map.new(&{to_string(&1.token), &1})
  rescue
    _ -> %{}
  end

  defp filename(build) do
    slug =
      (build.title || "guests")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 40)

    "#{if slug == "", do: "guests", else: slug}-guest-list.csv"
  end
end
