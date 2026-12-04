defmodule Autogenesis.AskMimi do
  @moduledoc """
  ASK MIMI AS AN AGENT (ASSISTANT-BLUEPRINT §3.5 / §4.5, Sep 21 2026).

  What shipped before was one model call whose reply was scanned for
  `[[marker: …]]` strings, capped at two buttons: "move it to Saturday, tell
  everyone and remind the drivers" got at most two cards with nothing tying
  them together, and "who hasn't paid?" worked only when the answer happened
  to be in the brief.

  Now it is a tool loop – the shape the page generator's research loop
  already proved (`AI.run_tool_loop/4`: ask, run the tools the model asked
  for, hand the results back, ask again, force an answer at the cap) – with
  its own tools:

    * LOOK-UP tools, host-scoped, reading the same projections the host's own
      screens read: who is coming / maybe / hasn't answered / waiting /
      hasn't paid, the bring list, the questions waiting, what Mimi will send
      and when, what she did, the saved answers.
    * `propose` – ONE CARD per call, as many as the request needs. A card
      never runs: it arrives on the desk as a plan the host confirms with
      "Do all" or one by one. The kinds and their arguments are exactly the
      manager's existing marker vocabulary, checked by the same parser
      (`Editing.card_for/4`) – the gates, the refusals in product words and
      the owner/co-host split are unchanged.
    * `set_job` – "handle the questions from now on" becomes a card that moves
      that job, the same write the jobs screen makes.

  The reply STREAMS: text reaches the host as it is written (`on_delta`),
  which is what makes a several-step answer feel alive instead of a spinner.
  Nothing here sends anything to a guest.

  WHAT A QUESTION COSTS (AI-DOOR-PLAN, Sep 22 2026). Every round re-sends the
  whole system prompt – the event's facts and its live data, up to ~10k
  tokens – and a question can take five rounds. The system prompt and the
  conversation so far are marked for the prompt cache, so rounds 2–5 read
  them at a tenth of the price; and the look-ups share ONE reading of the
  event's facts per question instead of rebuilding it per tool call. The
  tokens (and how many were read from the cache) come back in `usage` for
  the funnel.
  """

  require Logger

  alias Autogenesis.{Answers, Intents, Jobs, Plan, Rsvps, Sandbox}

  @endpoint "https://api.anthropic.com/v1/messages"
  @version "2023-06-01"
  @max_turns 5
  @max_tokens 1400

  @look_ups ~w(look_up_people look_up_bring_list look_up_questions look_up_plan look_up_done look_up_answers)

  @doc """
  Run one question. `ctx`: `%{build:, user_id:, owner?:, allowed:, card_ctx:}`
  (`allowed` = the marker kinds this host may be offered, `card_ctx` what a
  card is checked against). `on_delta` gets each piece of text as it streams.

  `{:ok, %{text:, actions:, lookups:, usage:}}` | `{:error, reason}`.
  """
  def run(system, history, question, ctx, on_delta \\ fn _ -> :ok end) do
    messages = history_messages(history) ++ [%{"role" => "user", "content" => question}]

    # The desk sends the two cached sections (`RuntimeLLM.agent_blocks/3`),
    # which carry how to act already; a plain string gets it appended.
    system = if is_list(system), do: system, else: system <> agent_section(ctx)

    try do
      loop(system, messages, ctx, on_delta, 0, [], [], 0)
    after
      Process.delete(:ask_facts)
      Process.delete(:ask_usage)
    end
  end

  defp loop(system, messages, ctx, on_delta, turn, texts, actions, lookups) do
    force_answer? = turn >= @max_turns - 1

    case stream_turn(system, cache_tail(messages), tools(ctx), force_answer?, on_delta) do
      {:ok, %{blocks: blocks, stop: stop}} ->
        text = blocks |> Enum.filter(&(&1["type"] == "text")) |> Enum.map_join("", & &1["text"])
        uses = Enum.filter(blocks, &(&1["type"] == "tool_use"))
        texts = if String.trim(text) == "", do: texts, else: texts ++ [text]

        if stop == "tool_use" and uses != [] and not force_answer? do
          {results, new_actions, looked} =
            Enum.reduce(uses, {[], [], 0}, fn use, {rs, as, n} ->
              {result, action} = run_tool(use, ctx)
              Logger.debug("AskMimi #{use["name"]} #{inspect(use["input"])} -> #{inspect(result)}")
              {rs ++ [%{"type" => "tool_result", "tool_use_id" => use["id"], "content" => result}], as ++ List.wrap(action), n + if(use["name"] in @look_ups, do: 1, else: 0)}
            end)

          if cards_only?(uses, text) do
            # A CARD ENDS THE QUESTION (LLM-CALLS-PLAN C, owner Sep 25 2026).
            # Nearly every question ends in a card, and asking the model again
            # only so it can say "offered" re-sent the whole prompt for one
            # sentence. The words it wrote before proposing are the answer; a
            # card the server refused says why, in the product's words.
            {:ok,
             %{
               text: (texts ++ refusals(results)) |> Enum.join("\n\n") |> String.trim(),
               actions: dedupe(actions ++ new_actions),
               lookups: lookups + looked,
               usage: Process.get(:ask_usage, %{})
             }}
          else
            messages = messages ++ [%{"role" => "assistant", "content" => blocks}, %{"role" => "user", "content" => results}]
            loop(system, messages, ctx, on_delta, turn + 1, texts, actions ++ new_actions, lookups + looked)
          end
        else
          {:ok,
           %{
             text: texts |> Enum.join("\n\n") |> String.trim(),
             actions: dedupe(actions),
             lookups: lookups,
             usage: Process.get(:ask_usage, %{})
           }}
        end

      {:error, _} = e ->
        e
    end
  end

  defp dedupe(actions), do: Enum.uniq_by(actions, &Jason.encode!/1)

  @doc false
  # Does this turn end the question? Only cards were asked for (no look-up,
  # whose answer the model still has to read) and the model wrote its words
  # in this same turn – with no words, it gets the round it needs to say them.
  def cards_only?(uses, text) do
    uses != [] and Enum.all?(uses, &(&1["name"] in ["propose", "set_job"])) and String.trim(to_string(text)) != ""
  end

  @doc false
  # The refusals the host should read: a card the server would not offer
  # carries its reason in product words (`Editing.card_for/4`'s note).
  def refusals(results) do
    for %{"content" => "Not offered: " <> why} <- results, do: why
  end

  # WALK-LOG journey 4: asked for an alert, the model sometimes wrote "set as
  # a card – nothing's watching until you tap it" and called nothing, so the
  # host read a promise with no card under it. The instruction against it is
  # in the agent section and the model still slips, so the platform keeps the
  # promise: an alert-shaped request, a reply that claims a card, and no card
  # gets the `remind` card the model meant to offer, carrying the host's own
  # words. It still only previews (`preview_watch` reads it, and refuses what
  # is not an alert) and nothing is watching until the host taps.
  @alert_ask ~r/\b(?:(?:tell|let|remind|notify|alert|ping|text|email|message) me\b.{0,12}\b(?:when|if|once|as soon as|the (?:night|morning|day|week)|\d+ (?:hours?|days?)|a week)|remind me\b|let me know\b|keep an eye on\b|watch (?:for|out for)\b)|^\s*(?:if|when|once|as soon as)\b.*\b(?:tell|remind|notify|alert|ping|text|email|message) me\b/i
  @claims_card ~r/\b(?:card|tap (?:it|watch it)|watch it)\b/i

  @doc false
  def alert_backstop([], question, text, allowed) when is_binary(question) and is_binary(text) do
    if "remind" in List.wrap(allowed) and Regex.match?(@alert_ask, question) and Regex.match?(@claims_card, text) do
      Logger.warning("AskMimi promised an alert card and offered none – backstop card added")
      [%{"kind" => "remind", "prompt" => String.slice(String.trim(question), 0, 300)}]
    else
      []
    end
  end

  def alert_backstop(actions, _question, _text, _allowed), do: actions

  # INCREMENTAL CACHING: a breakpoint on the newest message, so the next round
  # reads everything up to here from the cache and pays full price only for
  # what it adds. Applied to a copy – the stored conversation stays plain.
  @doc false
  def cache_tail([]), do: []

  def cache_tail(messages) do
    {last, rest} = List.pop_at(messages, -1)
    rest ++ [mark_cached(last)]
  end

  # Through the one switch (`Provider.cache_mark/2`): no mark in dev.
  defp mark_cached(%{"content" => text} = m) when is_binary(text),
    do: %{m | "content" => [Autogenesis.AI.Provider.cache_mark(%{"type" => "text", "text" => text}, true)]}

  defp mark_cached(%{"content" => [_ | _] = blocks} = m) do
    {last, rest} = List.pop_at(blocks, -1)
    %{m | "content" => rest ++ [Autogenesis.AI.Provider.cache_mark(last, true)]}
  end

  defp mark_cached(m), do: m

  # ONE reading of the event's facts per question: three look-ups read the
  # brief, and a question that uses all three used to build it three times.
  defp facts(build) do
    case Process.get(:ask_facts) do
      {id, facts} when id == build.id ->
        facts

      _ ->
        facts = Autogenesis.EventBrief.build(build.id)
        Process.put(:ask_facts, {build.id, facts})
        facts
    end
  end

  defp add_usage(%{} = u) do
    acc = Process.get(:ask_usage, %{})

    Process.put(
      :ask_usage,
      Enum.reduce(~w(input_tokens output_tokens cache_read_input_tokens cache_creation_input_tokens), acc, fn k, a ->
        case u[k] do
          n when is_integer(n) -> Map.update(a, k, n, &(&1 + n))
          _ -> a
        end
      end)
    )
  end

  defp add_usage(_), do: :ok

  # ── the prompt addition ──────────────────────────────────────────────────

  defp agent_section(ctx) do
    kinds = Enum.join(ctx[:allowed] || [], ", ")

    """

    ── HOW YOU ACT (this overrides every marker instruction above) ──
    You have TOOLS. Use them instead of markers, and never write [[...]] in your reply.
      * Before answering about specific people, what is on the bring list, questions
        waiting, what Mimi will send and when, or what she already did, LOOK IT UP with
        the look_up_* tools. Do not guess from the brief.
      * To offer an action, call `propose` once per action, with `kind` = the word after
        [[ in a marker above and `arg` = everything after its colon ("" when it takes
        none). Propose as many as the host's request needs – there is no limit of two.
        They reach the host as a plan to confirm; you never send or change anything
        yourself, so never say you did.
      * An alert the host asks for ("tell me when…") is set up by the card under
        your reply, when THEY tap Watch it. Say what it will watch; never "Set",
        "Done" or "I'm watching" – nothing is watching until they tap. So EVERY
        "tell me when / let me know / remind me" in this message gets a `remind`
        propose call in this reply; words saying you will watch, with no card,
        are a promise nothing keeps.
      * Earlier replies in this thread may end with a {platform: …} note naming the
        cards that went with them. The platform wrote it; never write one yourself.
        Those cards are not live now – a request in THIS message gets its own
        `propose` call, even when it repeats an earlier one.
      * To hand a job to Mimi or take one back ("handle the questions from now on"), call
        `set_job`.
      * Kinds you may propose here: #{kinds}, edit.
    Keep the reply short: two or three sentences on the host's desk, names and numbers
    from what you looked up. Say "your event" or the event's name – never "page",
    "app" or "platform" – and write each reply fresh rather than reusing a sentence
    from an earlier one.
    """
  end

  # ── tools ─────────────────────────────────────────────────────────────────

  @doc false
  # The desk's route test (scripts/desk_test.exs) dumps the tools verbatim.
  def __tools__, do: tools(nil)

  defp tools(_ctx) do
    [
      %{
        "name" => "look_up_people",
        "description" => "Who is in a group on this event, by name.",
        "input_schema" => %{
          "type" => "object",
          "properties" => %{"group" => %{"type" => "string", "enum" => ~w(going maybe no not_answered waitlist unpaid)}},
          "required" => ["group"]
        }
      },
      %{"name" => "look_up_bring_list", "description" => "What people are bringing or taking on – every list on the event (dishes, seats, shifts…), each under its own name: taken and still open.", "input_schema" => empty()},
      %{"name" => "look_up_questions", "description" => "Questions guests asked the host that are waiting for an answer.", "input_schema" => empty()},
      %{"name" => "look_up_plan", "description" => "What Mimi will send and when (Coming up), and every job with its position.", "input_schema" => empty()},
      %{"name" => "look_up_done", "description" => "What Mimi already sent, and what came of it.", "input_schema" => empty()},
      %{"name" => "look_up_answers", "description" => "The answers the host saved for guests' questions.", "input_schema" => empty()},
      %{
        "name" => "propose",
        "description" => "Offer the host ONE action as a card they confirm. Call once per action.",
        "input_schema" => %{
          "type" => "object",
          "properties" => %{
            "kind" => %{"type" => "string", "description" => "The marker kind, e.g. blast, change, remind, close_rsvp."},
            "arg" => %{"type" => "string", "description" => "What goes after the marker's colon, or empty."}
          },
          "required" => ["kind", "arg"]
        }
      },
      %{
        "name" => "set_job",
        "description" => "Offer to move one of Mimi's jobs (the host sees them on the desk's Autopilot page): off, ask (she asks the host first) or handle (she does it). A job that is simply on or off takes off or handle, meaning on. The countdown (its messages as the day gets closer, the asks to people who haven't answered included) is the job \"countdown\".",
        "input_schema" => %{
          "type" => "object",
          "properties" => %{
            "job" => %{"type" => "string", "description" => "The job's family, e.g. countdown, maybes, coverage, waitlist, questions, weather."},
            "position" => %{"type" => "string", "enum" => ~w(off ask handle)}
          },
          "required" => ["job", "position"]
        }
      }
    ]
  end

  defp empty, do: %{"type" => "object", "properties" => %{}}

  @doc false
  # {result text for the model, card | nil}
  def run_tool(%{"name" => "propose", "input" => input}, ctx) do
    kind = to_string(input["kind"] || "") |> String.trim() |> String.downcase()
    # HOUSE STYLE on a card's words too (WALK-LOG journey 4): the reply's text
    # was already given en dashes, but a card's words – a message to everyone
    # among them – arrive here as the tool's input and skipped that.
    arg = to_string(input["arg"] || "") |> Autogenesis.DraftRubric.normalize()

    case AutogenesisWeb.BuildChannel.Editing.card_for(kind, arg, ctx[:allowed] || [], ctx[:card_ctx] || %{}) do
      %{} = card -> {"Offered to the host as a card.", card}
      [_ | _] = cards -> {"Offered to the host as cards.", cards}
      {:note, msg} -> {"Not offered: " <> msg, nil}
      _ -> {"That can't be offered here – it isn't something this host can do from the desk.", nil}
    end
  end

  def run_tool(%{"name" => "set_job", "input" => %{"job" => job, "position" => pos}}, ctx) do
    build = ctx[:build]
    # UX-AUDIT-12 H2: the countdown's row is plain "arc" – "watch:arc" found
    # nothing, so Mimi could never switch it (and the asks live in it now).
    # "chase" (the asks' old job) is read as the countdown too.
    id =
      case to_string(job) do
        j when j in ["countdown", "arc", "chase"] -> "arc"
        "watch:" <> _ = j -> j
        j -> "watch:" <> j
      end

    case Enum.find(Jobs.list(build, ctx[:user_id]), &(&1["id"] == id)) do
      %{"positions" => positions} = row ->
        # An On/Off job (ASKING-PLAN: the asks) has no Ask me / Handle it –
        # "keep the countdown going" means On.
        pos = if pos in ["ask", "handle"] and positions == ~w(off on), do: "on", else: pos

        if pos in positions do
          {"Offered to the host as a card.", %{"kind" => "job", "id" => id, "to" => pos, "title" => row["title"], "from" => row["position"]}}
        else
          {"This host can't set that job that way.", nil}
        end

      _ ->
        {"There's no such job on this event.", nil}
    end
  end

  def run_tool(%{"name" => name} = use, ctx) when name in @look_ups do
    {look_up(name, use["input"] || %{}, ctx[:build]), nil}
  rescue
    e ->
      Logger.warning("AskMimi #{name} failed: #{Exception.message(e)}")
      {"That couldn't be read just now.", nil}
  end

  def run_tool(_use, _ctx), do: {"Unknown tool.", nil}

  defp look_up("look_up_people", %{"group" => group}, build) do
    names = people(build, group)

    case names do
      [] -> "Nobody in that group."
      list -> "#{length(list)}: " <> Enum.join(Enum.take(list, 60), ", ") <> if(length(list) > 60, do: " …", else: "")
    end
  end

  defp look_up("look_up_bring_list", _input, build) do
    facts = facts(build)

    case Map.get(facts, :claims) || [] do
      [] ->
        "This event has no bring list."

      claims ->
        line = fn c ->
          who = Enum.join(List.wrap(Map.get(c, :holders) || Map.get(c, :holder_names)), ", ")
          "#{c.item}: #{c.have} of #{c.needed}#{if who != "", do: " (#{who})", else: ""}"
        end

        # SEVERAL LISTS (owner, Sep 30 2026): each under the name the host
        # gave it, so a carpool's seats never read as dishes.
        case claims |> Enum.map(&Map.get(&1, :list_name)) |> Enum.uniq() do
          [_one] ->
            Enum.map_join(claims, "\n", line)

          names ->
            by = Enum.group_by(claims, &Map.get(&1, :list_name))
            Enum.map_join(names, "\n\n", fn n -> "On \"#{n || "the list"}\":\n" <> Enum.map_join(by[n], "\n", &("  " <> line.(&1))) end)
        end
    end
  end

  defp look_up("look_up_questions", _input, build) do
    facts = facts(build)

    case Map.get(facts, :open_questions) || [] do
      [] -> "No questions are waiting."
      qs -> Enum.map_join(qs, "\n", fn q -> "#{q[:from] || "Someone"} (#{q[:source]}): #{q[:body]}" end)
    end
  end

  defp look_up("look_up_plan", _input, build) do
    facts = facts(build)
    jobs = Jobs.list(build, build.owner_id)
    %{"dated" => dated, "if" => ifs} = Plan.coming(build, facts, jobs)

    lines =
      Enum.map(dated, fn l -> "#{l["at"]} – #{l["title"]} → #{l["audience"] || "?"} (#{l["state"]})" end) ++
        Enum.map(ifs, fn l -> "If #{l["when"]}: #{l["then"]}" end)

    job_lines = Enum.map(jobs, fn j -> "#{j["title"]}: #{j["position"]}" end)
    "COMING UP\n" <> Enum.join(lines, "\n") <> "\n\nJOBS\n" <> Enum.join(job_lines, "\n")
  end

  defp look_up("look_up_done", _input, build) do
    case Intents.sent(build.id, 15) do
      [] -> "Mimi hasn't sent anything by herself yet."
      rows -> Enum.map_join(rows, "\n", fn r -> "#{r.sent_at} – #{r.title}#{if r.result, do: " (#{r.result})", else: ""}" end)
    end
  end

  defp look_up("look_up_answers", _input, build) do
    case Answers.list(build) do
      [] -> "No saved answers."
      items -> Enum.map_join(items, "\n", fn a -> "#{a["q"]} → #{a["text"]} (#{a["state"]})" end)
    end
  end

  defp look_up(_, _, _), do: "Unknown."

  defp people(build, group) do
    rows = Rsvps.list(build.id)

    keys =
      case group do
        g when g in ["going", "maybe", "no"] ->
          rows |> Enum.filter(&(&1.status == g and Rsvps.admitted?(&1))) |> Enum.map(&to_string(&1.member_key))

        "unpaid" ->
          Rsvps.unpaid_keys(build.id) |> Enum.map(&to_string/1)

        "waitlist" ->
          ast = decode(build.raw_code)

          case Rsvps.waitlist_collection(ast) do
            nil -> []
            coll -> build.id |> Rsvps.waitlist_rows(coll) |> Enum.map(&to_string(&1["customer_token"] || &1["created_by"] || ""))
          end

        "not_answered" ->
          answered = MapSet.new(rows, &to_string(&1.member_key))
          hosts = MapSet.new(Rsvps.host_keys(build.id))

          (Enum.map(Sandbox.audience_user_ids(build.id), &to_string/1) ++ Enum.map(Autogenesis.Participants.list_joined(build.id), & &1.token))
          |> Enum.uniq()
          |> Enum.reject(&(MapSet.member?(answered, &1) or MapSet.member?(hosts, &1)))

        _ ->
          []
      end
      |> Enum.reject(&(&1 == ""))

    # One per PERSON, then named (UX-AUDIT-11 L6): de-duplicating the names
    # merged two unnamed guests – both "Guest" – into one, and Mimi said
    # "3 going" for 4. Two people called Sam are two people.
    keys = Enum.uniq(keys)
    names = Rsvps.member_names(build.id, keys)
    Enum.map(keys, &Map.get(names, &1, "Someone"))
  end

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = m} -> m
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp history_messages(history) when is_list(history) do
    history
    |> Enum.flat_map(fn
      %{role: r, content: c} when r in ["user", "assistant"] and is_binary(c) and c != "" -> [%{"role" => r, "content" => c}]
      %{"role" => r, "content" => c} when r in ["user", "assistant"] and is_binary(c) and c != "" -> [%{"role" => r, "content" => c}]
      _ -> []
    end)
    |> Enum.take(-12)
    |> collapse_roles()
  end

  defp history_messages(_), do: []

  # Anthropic wants alternating roles starting with the user.
  defp collapse_roles(msgs) do
    msgs
    |> Enum.reduce([], fn %{"role" => role} = m, acc ->
      case acc do
        [%{"role" => ^role} = last | rest] -> [%{last | "content" => last["content"] <> "\n\n" <> m["content"]} | rest]
        _ -> [m | acc]
      end
    end)
    |> Enum.reverse()
    |> Enum.drop_while(&(&1["role"] != "user"))
  end

  # ── one streamed turn ────────────────────────────────────────────────────

  @doc false
  def stream_turn(system, messages, tools, force_answer?, on_delta) do
    # Tests stand in for the model here, like `AI.tool_call/4`'s fixture:
    # `fn system, messages -> {:ok, %{blocks:, stop:}} end`.
    case Application.get_env(:autogenesis, :ask_stream_fixture) do
      f when is_function(f, 2) -> f.(system, messages)
      _ -> stream_turn_live(system, messages, tools, force_answer?, on_delta)
    end
  end

  defp stream_turn_live(system, messages, tools, force_answer?, on_delta) do
    model = Autogenesis.AI.Provider.platform_model()

    payload =
      %{
        "model" => model,
        "max_tokens" => @max_tokens,
        # Cached: the same event context on every round of this question.
        "system" => Autogenesis.AI.Provider.build_system_blocks(system),
        "messages" => messages,
        "tools" => tools,
        "stream" => true
      }
      |> then(fn p -> if force_answer?, do: Map.put(p, "tool_choice", %{"type" => "none"}), else: p end)

    Process.put(:ask_sse, %{buf: "", blocks: %{}, stop: nil})

    into = fn {:data, data}, {req, resp} ->
      consume(data, on_delta)
      {:cont, {req, resp}}
    end

    case Autogenesis.AI.Provider.model_post(@endpoint,
           headers: [{"x-api-key", Autogenesis.AI.Provider.claude_api_key()}, {"anthropic-version", @version}],
           json: payload,
           into: into,
           receive_timeout: 45_000,
           retry: false
         ) do
      {:ok, %{status: 200}} ->
        %{blocks: blocks, stop: stop} = Process.get(:ask_sse)

        ordered =
          blocks
          |> Enum.sort_by(fn {i, _} -> i end)
          |> Enum.map(fn {_i, b} -> finish_block(b) end)

        {:ok, %{blocks: ordered, stop: stop}}

      {:ok, %{status: status}} ->
        # The API's own reason is the body, and a refused request's body goes
        # through the stream reader like any other – it never ends in a blank
        # line, so it is still in the buffer. Without it a 400 is just "400".
        %{buf: body} = Process.get(:ask_sse)
        Logger.warning("AskMimi stream #{status}: #{String.slice(body, 0, 600)}")
        {:error, {:http, status}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  rescue
    e ->
      Logger.warning("AskMimi stream failed: #{Exception.message(e)}")
      {:error, :exception}
  after
    Process.delete(:ask_sse)
  end

  # The blocks a stream of server-sent events reads back to, as the next round
  # replays them – for tests that hold the reader to the API's own shapes.
  @doc false
  def read_stream_for_test(chunks) when is_list(chunks) do
    Process.put(:ask_sse, %{buf: "", blocks: %{}, stop: nil})
    Enum.each(chunks, &consume(&1, fn _ -> :ok end))
    %{blocks: blocks, stop: stop} = Process.get(:ask_sse)
    %{blocks: blocks |> Enum.sort_by(fn {i, _} -> i end) |> Enum.map(fn {_i, b} -> finish_block(b) end), stop: stop}
  after
    Process.delete(:ask_sse)
    Process.delete(:ask_usage)
  end

  # Server-sent events arrive in arbitrary chunks: keep the tail that did not
  # end in a blank line for the next chunk.
  defp consume(data, on_delta) do
    st = Process.get(:ask_sse)
    parts = String.split(st.buf <> data, "\n\n")
    {complete, [rest]} = Enum.split(parts, -1)

    st = Enum.reduce(complete, %{st | buf: rest}, fn event, acc -> handle_event(event, acc, on_delta) end)
    Process.put(:ask_sse, st)
  end

  defp handle_event(event, st, on_delta) do
    data =
      event
      |> String.split("\n")
      |> Enum.find_value(fn
        "data: " <> json -> json
        _ -> nil
      end)

    case data && Jason.decode(data) do
      {:ok, %{"type" => "content_block_start", "index" => i, "content_block" => block}} ->
        put_in(st, [:blocks, i], Map.put(block, "partial", ""))

      {:ok, %{"type" => "content_block_delta", "index" => i, "delta" => %{"type" => "text_delta", "text" => t}}} ->
        # HOUSE STYLE where a model writes to the host (WALK-LOG journey 3):
        # en dashes, never em. A dash is one character, so no delta splits it.
        t = String.replace(t, "—", "–")
        on_delta.(t)
        update_in(st, [:blocks, i], fn b -> Map.update(b || %{"type" => "text", "text" => ""}, "text", t, &(&1 <> t)) end)

      {:ok, %{"type" => "content_block_delta", "index" => i, "delta" => %{"type" => "input_json_delta", "partial_json" => j}}} ->
        update_in(st, [:blocks, i], fn b -> Map.update(b || %{}, "partial", j, &(&1 <> j)) end)

      # THE MODEL'S THINKING GOES BACK AS IT CAME (WALK-LOG journey 3). After a
      # look-up the whole assistant turn is replayed, thinking blocks included,
      # and the API refuses a thinking block with no thinking or no signature
      # ("each thinking block must contain thinking") – so every question that
      # needed a look-up fell back on its second round. Never shown to anyone.
      {:ok, %{"type" => "content_block_delta", "index" => i, "delta" => %{"type" => "thinking_delta", "thinking" => t}}} ->
        update_in(st, [:blocks, i], fn b -> Map.update(b || %{"type" => "thinking"}, "thinking", t, &(&1 <> t)) end)

      {:ok, %{"type" => "content_block_delta", "index" => i, "delta" => %{"type" => "signature_delta", "signature" => s}}} ->
        update_in(st, [:blocks, i], fn b -> Map.update(b || %{"type" => "thinking"}, "signature", s, &(&1 <> s)) end)

      # Input and cache counts arrive at the start; the output count at the
      # end (message_delta carries the running total, so the start's
      # placeholder is not added).
      {:ok, %{"type" => "message_start", "message" => %{"usage" => %{} = u}}} ->
        add_usage(Map.delete(u, "output_tokens"))
        st

      {:ok, %{"type" => "message_delta", "delta" => %{"stop_reason" => r}} = ev} ->
        add_usage(ev["usage"])
        %{st | stop: r}

      _ ->
        st
    end
  end

  defp finish_block(%{"type" => "tool_use"} = b) do
    input =
      case Jason.decode(b["partial"] || "") do
        {:ok, %{} = m} -> m
        _ -> b["input"] || %{}
      end

    b |> Map.delete("partial") |> Map.put("input", input)
  end

  defp finish_block(%{"type" => "text"} = b), do: b |> Map.delete("partial") |> Map.put_new("text", "")
  defp finish_block(b), do: Map.delete(b, "partial")
end
