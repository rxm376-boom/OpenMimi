defmodule Autogenesis.Answers do
  @moduledoc """
  THE ANSWER LIST (ASSISTANT-BLUEPRINT §3.4, Sep 21 2026 – D3, owner: yes).

  Short question → answer pairs the host approved. Mimi answers a guest's
  question ONLY with one of these: a model reads the question and PICKS an
  answer by id, or says none – it never writes a word a guest will read. That
  is the FIRM rule kept exactly: every word a guest gets was approved by the
  host; the model only chooses which.

  It replaces `Watchers.details_answer/3`, which answered only messages
  containing "what time", "when", "where" or "address".

  ## Where answers come from

    * **The event's own details**, live: when, where, what it costs, how to
      get in. Stored as a switch, not as text – the words are drawn from the
      details at the moment they are used, so moving the date never leaves a
      saved answer saying the old one. Suggested until the host approves them.
    * **The event's Q&A box**: an answer the host already gave there is their
      words by definition, and becomes a saved answer.
    * **The host, from use**: answering a new question on the desk or in the
      chat offers "Save as an answer", and the next person who asks it gets it
      from Mimi.
    * **The host's usual answers** (`users.host_defaults["mimi"]["answers"]`),
      copied in when a new event starts.

  Store row `"answers"` per event:

      %{"items" => [%{"id", "q", "a" | nil, "live" => "when"|"where"|"cost"|"arrival" | nil,
                     "state" => "approved"|"suggested", "source", "at"}]}
  """

  require Logger
  alias Autogenesis.{ReadScope, Repo, Sandbox}

  @key "answers"
  @matches_key "answer_matches"
  @max_items 60
  @max_q 200
  @max_a 600

  @live [
    {"when", "What time does it start?"},
    {"where", "Where is it?"},
    {"cost", "How much does it cost?"},
    {"arrival", "How do I get in when I arrive?"}
  ]

  # ── the list ──────────────────────────────────────────────────────────────

  @doc "Every saved answer on this event, each with its text as it reads now."
  def list(build) do
    build |> items() |> Enum.map(&render(build, &1)) |> Enum.reject(&is_nil(&1["text"]))
  end

  @doc "The approved ones – the only ones Mimi may answer with."
  def approved(build), do: build |> list() |> Enum.filter(&(&1["state"] == "approved"))

  defp items(%{id: id}) when is_integer(id) do
    case Sandbox.Store.get_raw(id, @key, nil) do
      %{"items" => list} when is_list(list) -> Enum.filter(list, &is_map/1)
      _ -> []
    end
  rescue
    _ -> []
  end

  defp items(_), do: []

  # A human and their agent edit the same bounded list. Serialize the read
  # and replacement, including first writes when the Store row doesn't exist.
  defp locked(build, fun) do
    {:ok, result} = Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", ["event-answers:#{build.id}"])
      for key <- [@key, @matches_key, "answers_dropped"], do: ReadScope.forget({:store, build.id, key})
      fun.()
    end)
    result
  end

  defp put_items(%{id: id}, items) do
    Sandbox.Store.put_quiet(id, @key, %{"items" => Enum.take(items, @max_items)})
    # A changed list can change what a waiting question matches.
    Sandbox.Store.put_quiet(id, @matches_key, %{})
    :ok
  end

  @doc """
  One answer with its words: a live answer drawn from the details now, or nil
  when the detail it speaks for is blank (no place yet – nothing to say).
  """
  def render(build, %{"live" => live} = item) when is_binary(live) do
    Map.put(item, "text", live_text(build, live))
  end

  def render(_build, %{"a" => a} = item) when is_binary(a), do: Map.put(item, "text", a)
  def render(_build, _item), do: nil

  defp live_text(build, "when") do
    line =
      case Autogenesis.Occurrence.next_iso(build) do
        iso when is_binary(iso) -> Autogenesis.ShareCopy.day_phrase(iso)
        _ -> nil
      end

    time = Autogenesis.ShareCopy.time_phrase(Map.get(build, :start_time), Map.get(build, :end_time))

    case {line, time} do
      {nil, nil} -> nil
      {l, nil} -> "It's on #{l}."
      {nil, t} -> "It starts at #{t}."
      {l, t} -> "It's on #{l}, at #{t}."
    end
  rescue
    _ -> nil
  end

  defp live_text(build, "where") do
    case get_in(Map.get(build, :location) || %{}, ["name"]) do
      v when is_binary(v) and v != "" -> "It's at #{v} – the address is on the event."
      _ -> nil
    end
  end

  defp live_text(build, "cost") do
    case Autogenesis.ShareCopy.cost_phrase(Map.get(build, :cost_per_person), Map.get(build, :cost_currency)) do
      p when is_binary(p) and p != "" -> "It's #{p} per person."
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp live_text(build, "arrival") do
    case Map.get(build, :arrival_note) do
      n when is_binary(n) -> if(String.trim(n) == "", do: nil, else: String.trim(n))
      _ -> nil
    end
  end

  defp live_text(_, _), do: nil

  @doc """
  Suggest the answers this event can already give – its details (live) and
  the answers the host gave in its Q&A box – without touching any the host
  has already saved, approved or deleted. Idempotent: run whenever the list
  is opened, so a Q&A answer given since shows up.
  """
  def seed(build), do: locked(build, fn -> seed_locked(build) end)

  defp seed_locked(build) do
    current = items(build)
    known = MapSet.new(current, & &1["id"])
    dropped = MapSet.new(dropped(build))

    live =
      for {live, q} <- @live,
          id = "live:" <> live,
          not MapSet.member?(known, id),
          not MapSet.member?(dropped, id),
          live_text(build, live) != nil do
        %{"id" => id, "q" => q, "live" => live, "state" => "suggested", "source" => "details", "at" => now()}
      end

    qa =
      for {q, a, row_id} <- qa_answers(build),
          id = "qa:" <> row_id,
          not MapSet.member?(known, id),
          not MapSet.member?(dropped, id) do
        # The host already wrote these, to every guest, on the page.
        %{"id" => id, "q" => clip(q, @max_q), "a" => clip(a, @max_a), "state" => "approved", "source" => "qa", "at" => now()}
      end

    if live ++ qa != [], do: put_items(build, current ++ live ++ qa)
    list(build)
  end

  defp qa_answers(%{id: id, raw_code: raw}) when is_integer(id) do
    ast =
      case Jason.decode(raw || "") do
        {:ok, %{} = m} -> m
        _ -> %{}
      end

    ast
    |> Autogenesis.Questions.collections()
    |> Enum.flat_map(fn coll ->
      id
      |> Autogenesis.Collections.list(coll)
      |> Enum.filter(&Autogenesis.Questions.answered?/1)
      |> Enum.flat_map(fn row ->
        q = String.trim(to_string(row["question"] || ""))
        a = String.trim(to_string(row["answer"] || ""))
        if q != "" and a != "" and row["id"], do: [{q, a, "#{coll}:#{row["id"]}"}], else: []
      end)
    end)
  rescue
    _ -> []
  end

  defp qa_answers(_), do: []

  @doc """
  Save an answer – a new one, or a change to one (by `"id"`). A host's own
  words are approved as they are saved. `source` says where it came from
  (desk | chat | jobs | usual). `{:ok, item}` | `{:error, msg}`.
  """
  def save(build, attrs, source \\ "jobs") when is_map(attrs),
    do: locked(build, fn -> save_locked(build, attrs, source) end)

  defp save_locked(build, attrs, source) do
    q = attrs["q"] |> to_string() |> String.trim() |> clip(@max_q)
    a = attrs["a"] |> to_string() |> String.trim() |> clip(@max_a)
    current = items(build)

    case Enum.find(current, &(&1["id"] == attrs["id"])) do
      %{"live" => live} = item when is_binary(live) ->
        # A live answer's words are the details'; the host can approve it,
        # reword its question, or take it off – not rewrite its answer here.
        updated = item |> Map.put("state", "approved") |> then(&if(q != "", do: Map.put(&1, "q", q), else: &1))
        put_items(build, replace(current, updated))
        {:ok, render(build, updated)}

      %{} = item ->
        cond do
          q == "" or a == "" -> {:error, "Write the question and the answer."}
          true ->
            updated = Map.merge(item, %{"q" => q, "a" => a, "state" => "approved"})
            put_items(build, replace(current, updated))
            {:ok, render(build, updated)}
        end

      nil ->
        cond do
          is_binary(attrs["id"]) and attrs["id"] != "" -> {:error, "That saved answer is gone."}
          q == "" or a == "" ->
            {:error, "Write the question and the answer."}

          length(current) >= @max_items ->
            {:error, "That's as many answers as an event can keep – take one off first."}

          true ->
            item = %{"id" => new_id(), "q" => q, "a" => a, "state" => "approved", "source" => source, "at" => now()}
            put_items(build, current ++ [item])

            Autogenesis.Funnel.track("answer_saved", %{user_id: Map.get(build, :owner_id), build_id: build.id, props: %{"source" => source}})
            {:ok, render(build, item)}
        end
    end
  end

  @doc "Approve one existing suggestion using its current words."
  def approve(build, id) when is_binary(id) do
    locked(build, fn ->
      case Enum.find(items(build), &(&1["id"] == id)) do
        nil -> {:error, "That saved answer is gone."}
        item -> save_locked(build, Map.take(item, ~w(id q a)), "desk")
      end
    end)
  end

  @doc "Approve every suggested answer at once (the one-pass check)."
  def approve_all(build), do: locked(build, fn -> approve_all_locked(build) end)

  defp approve_all_locked(build) do
    put_items(build, Enum.map(items(build), &Map.put(&1, "state", "approved")))
    list(build)
  end

  @doc "Take one off. A seeded one stays off – it is remembered as dropped."
  def delete(build, id) when is_binary(id), do: locked(build, fn -> delete_locked(build, id) end)

  defp delete_locked(build, id) do
    put_items(build, Enum.reject(items(build), &(&1["id"] == id)))

    if String.starts_with?(id, "live:") or String.starts_with?(id, "qa:"),
      do: Sandbox.Store.put_quiet(build.id, "answers_dropped", %{"ids" => Enum.uniq([id | dropped(build)])})

    list(build)
  end

  defp dropped(%{id: id}) do
    case Sandbox.Store.get_raw(id, "answers_dropped", nil) do
      %{"ids" => ids} when is_list(ids) -> ids
      _ -> []
    end
  rescue
    _ -> []
  end

  defp replace(items, %{"id" => id} = updated), do: Enum.map(items, &if(&1["id"] == id, do: updated, else: &1))

  # ── matching ──────────────────────────────────────────────────────────────

  @doc """
  The answer a question matched, as the text a guest would get, or nil. Read
  from the per-event cache `ensure_match/3` fills – the watchers are pure and
  never call a model.
  """
  def matched(build, question_key) when is_binary(question_key) do
    case cached(build, question_key) do
      id when is_binary(id) and id != "none" ->
        Enum.find_value(approved(build), fn item -> if item["id"] == id, do: item["text"] end)

      _ ->
        nil
    end
  end

  def matched(_, _), do: nil

  @doc "One approved answer's text by id, or nil."
  def text_of(build, id) when is_binary(id) do
    Enum.find_value(approved(build), fn item -> if item["id"] == id, do: item["text"] end)
  end

  def text_of(_, _), do: nil

  @doc "Every cached match for these question keys, as texts (for the brief)."
  def matched_texts(build, keys) when is_list(keys) do
    approved = approved(build)
    cache = matches(build)

    Map.new(keys, fn k ->
      text =
        case Map.get(cache, k) do
          id when is_binary(id) and id != "none" -> Enum.find_value(approved, &if(&1["id"] == id, do: &1["text"]))
          _ -> nil
        end

      {k, text}
    end)
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp matches(%{id: id}) when is_integer(id) do
    case Sandbox.Store.get_raw(id, @matches_key, nil) do
      %{} = m -> m
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp matches(_), do: %{}

  defp cached(build, key), do: Map.get(matches(build), key)

  @doc """
  Queue a match for each question with no cached answer yet. Cheap to call
  on every desk and every lane run: one Store read, and a job only for a
  question never seen (unique per question).

  ONLY WHILE THE QUESTIONS JOB IS HANDLE IT (owner, Sep 25 2026 –
  MESSAGES-PLAN). This used to pick for every waiting question so the desk
  row could show the words ready, with the job off as well: a suggestion the
  host never asked for, a model call each, and words that are theirs but not
  chosen by them for this guest. With the job off a question simply waits
  for the host's own answer.
  """
  def ensure_matches(%{id: build_id} = build, questions) when is_integer(build_id) and is_list(questions) do
    cache = matches(build)

    if approved(build) != [] and Autogenesis.Manager.handed_over?(build, "questions") do
      for q <- questions, key = question_key(q), is_binary(key), not Map.has_key?(cache, key) do
        # A private question already waiting was pushed to the hosts when it
        # came in (the job was off then): Mimi may still answer it, but a miss
        # must not push them about it a second time.
        extra =
          if q[:source] == :private and is_integer(q[:id]),
            do: %{"private_message_id" => q[:id], "notified" => true},
            else: %{}

        Autogenesis.Workers.AnswerMatch.enqueue(build_id, key, q[:body] || q["body"] || "", extra)
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  def ensure_matches(_, _), do: :ok

  @doc "A question's cache key: its source and id."
  def question_key(%{source: s, id: id}) when not is_nil(id), do: "#{s}:#{id}"
  def question_key(%{"source" => s, "id" => id}) when not is_nil(id), do: "#{s}:#{id}"
  def question_key(_), do: nil

  @doc """
  PICK an answer for one question with a model call that returns an answer id
  or "none" – never text. Stores the pick. `{:ok, id | "none"}`.
  """
  def match(build, question_key, question_text) when is_binary(question_text) do
    approved = approved(build)

    pick =
      cond do
        approved == [] -> "none"
        String.trim(question_text) == "" -> "none"
        true -> ask_model(approved, question_text)
      end

    locked(build, fn ->
      # A host may edit or withdraw an answer while selection is in flight.
      if approved(build) == approved do
        Sandbox.Store.put_quiet(build.id, @matches_key, Map.put(matches(build), question_key, pick))
        {:ok, pick}
      else
        {:ok, "none"}
      end
    end)
  end

  @tool %{
    name: "pick_answer",
    description: "Pick the saved answer that fully answers the guest's question, or none.",
    input_schema: %{
      "type" => "object",
      "properties" => %{"answer_id" => %{"type" => "string", "description" => "The id of the saved answer, or \"none\"."}},
      "required" => ["answer_id"]
    }
  }

  defp ask_model(approved, question) do
    listing = Enum.map_join(approved, "\n", fn a -> "- id=#{a["id"]} | Q: #{a["q"]} | A: #{a["text"]}" end)

    system = """
    A guest asked the host of an event a question. The host has saved these answers:

    #{listing}

    Pick the ONE saved answer that fully answers the guest's question. If none does – if the
    question asks something different, asks for more than an answer says, or is not a
    question at all – pick "none". Never guess: a wrong answer reaches the guest in the
    host's name. Reply with the tool only.
    """

    # The platform model (AI-DOOR-PLAN): this was the one lane with no config
    # line, so it kept running on its Haiku default after every other call
    # moved to Sonnet – and it is the call that decides what a guest is told.
    case Autogenesis.AI.tool_call(system, "Guest's question: " <> String.slice(question, 0, 600), @tool, max_tokens: 100) do
      {:ok, %{"answer_id" => id}, _usage} when is_binary(id) ->
        if Enum.any?(approved, &(&1["id"] == id)), do: id, else: "none"

      _ ->
        "none"
    end
  rescue
    e ->
      Logger.warning("Answers.match failed: #{Exception.message(e)}")
      "none"
  end

  @doc """
  Copy the host's usual answers into a new event (`users.host_defaults`).
  Only the host's own saved words – never a live one's text, which belongs to
  the event it was drawn from.
  """
  def adopt(build, usual) when is_list(usual), do: locked(build, fn -> adopt_locked(build, usual) end)
  def adopt(_build, _), do: :ok

  defp adopt_locked(build, usual) do
    current = items(build)
    have = MapSet.new(current, &String.downcase(String.trim(&1["q"] || "")))

    # Deduped against what the event has AND within the list itself, by the
    # question – the same question twice is one answer, whoever wrote it.
    {fresh, _seen} =
      Enum.reduce(usual, {[], have}, fn
        %{"q" => q, "a" => a}, {acc, seen} when is_binary(q) and is_binary(a) ->
          k = String.downcase(String.trim(q))

          if k == "" or MapSet.member?(seen, k) do
            {acc, seen}
          else
            item = %{"id" => new_id(), "q" => clip(q, @max_q), "a" => clip(a, @max_a), "state" => "approved", "source" => "usual", "at" => now()}
            {acc ++ [item], MapSet.put(seen, k)}
          end

        _, acc ->
          acc
      end)

    if fresh != [], do: put_items(build, current ++ fresh)
    :ok
  end

  @doc "The host's own saved words on this event, for \"Use on new events\"."
  def own(build) do
    for %{"a" => a, "q" => q, "state" => "approved"} = item <- items(build), is_binary(a), not is_binary(item["live"]), do: %{"q" => q, "a" => a}
  end

  defp clip(s, n) when is_binary(s), do: String.slice(s, 0, n)
  defp clip(_, _), do: ""

  # A saved answer's id outlives the server: it is stored on the event and in
  # the match cache. `System.unique_integer/1` restarts at every deploy, so two
  # answers on one event could share an id and a guest got the other one's
  # words (UX-AUDIT-11 H3). The repair of ids already doubled is the
  # 20260924120000 migration.
  defp new_id, do: "a:" <> Ecto.UUID.generate()

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
