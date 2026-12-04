defmodule Autogenesis.EventAlert do
  @moduledoc """
  EVENT-ALERTS-PLAN §3.2–§3.4 and §7 — a host's alert, framed as the event
  patterns hosts actually ask for, with a preview that shows what Mimi
  understood BEFORE anything is saved.

  ## One table, three readers

  `@kinds` and `@count_facts` are the contract. The model's tool schema and
  examples are rendered from them (`tool/0`, `system_prompt/0`), the validator
  refuses anything outside them (`preview/2`), and the sentence writer speaks
  from them (`sentence/2`). A fifth kind is one row, one compile clause and one
  sentence clause.

      count  "when 20 people RSVP", "if rain goes over 60%"    one fact clause
      time   "the night before", "2 hours before it starts"    a bounded window on a clock fact
      still  "if turkey is still unclaimed by Friday"          a clock clause AND a condition
      named  "when Sam answers", "when someone takes the ice"  a `has` clause on a list fact

  Every kind compiles to an ordinary `event` notification rule: no engine,
  worker, table or scheduler of its own. `Trigger.crossing/3` makes each fire
  once per crossing.

  ## What an alert may do

  Tell the host who set it — always. Optionally close or reopen RSVPs
  (`Manager.alert_verbs/0`), which still runs only while the `alerts` family
  is handed over (the preview warns when it is not). Since AUTOMATIONS (owner,
  Sep 25 2026) it may also change one of the page's own values, change what
  the page shows (`Autogenesis.AutomationEdit`, worked out before the tap)
  and tell everyone on the event in words the host reads before the tap. It
  never moves the date or messages some guests rather than all – that is
  refused in words – and a trigger that would need judging every time it is
  checked is refused outright (`too_complex/0`).

  ## The sentence is the platform's

  The model fills a shape; it never writes what the host reads. `sentence/2`
  does, deterministically, and that one sentence is the preview row, the
  rule's `display_text`, the alert's page title, Activity's line and the push
  title. The resolved date rides separately as `detail`, because the date can
  move and a stored title must not go stale with it.
  """

  require Logger

  alias Autogenesis.EventFacts
  alias Autogenesis.Notifications.Trigger

  # A time alert matches for this many hours after its moment — so a rule the
  # sweeper looks at a little late still fires, and one created (or kept
  # through a date move) long after its moment never does (§7 R4).
  @grace_hours 3

  @default_morning "09:00"

  @kinds %{
    "count" => "a number about the event crosses a line",
    "time" => "a moment around the event arrives",
    "still" => "something is still true by a day",
    "named" => "a named person answers, or a named bring-list item is taken"
  }

  # THE COUNT FACTS a host may watch, and how each is said. `up` is read for
  # gte/gt, `down` for lte/lt; `%n` is the number. `body` is the push text,
  # with `${fact}` filled at fire time. `unit` decides how a strict comparison
  # is worded: `:count` shifts the number (gt 19 is "20"), `:level` keeps it.
  @count_facts %{
    "going" => %{up: "When %n people are going", down: "If fewer than %n are going", body: "${going} people are going", unit: :count},
    "maybe" => %{up: "When %n people say maybe", down: "If fewer than %n say maybe", body: "${maybe} people say maybe", unit: :count},
    "no" => %{up: "When %n people say no", down: "If fewer than %n say no", body: "${no} people said no", unit: :count},
    "responded" => %{up: "When %n people have answered", down: "If fewer than %n have answered", body: "${responded} people have answered", unit: :count},
    "not_responded" => %{up: "When %n people still haven't answered", down: "When fewer than %n still haven't answered", body: "${not_responded} still haven't answered", unit: :count},
    "headcount" => %{up: "When the headcount reaches %n", down: "If the headcount drops below %n", body: "Headcount is ${headcount}", unit: :count},
    "spots_left" => %{up: "When %n spots open up", down: "When only %n spots are left", body: "${spots_left} spots left", unit: :count},
    "waiting" => %{up: "When %n people are on the waitlist", down: "When fewer than %n are on the waitlist", body: "${waiting} on the waitlist", unit: :count},
    "pending" => %{up: "When %n people are waiting for your OK", down: "When fewer than %n are waiting for your OK", body: "${pending} waiting for your OK", unit: :count},
    "open_claims" => %{up: "When %n bring-list spots are still open", down: "When fewer than %n bring-list spots are open", body: "${open_claims} bring-list spots open", unit: :count},
    "claimed_items" => %{up: "When %n bring-list items are taken", down: "If fewer than %n bring-list items are taken", body: "${claimed_items} bring-list items taken", unit: :count},
    "asks_owing" => %{up: "When %n people still owe an answer to your question", down: "When fewer than %n still owe an answer", body: "${asks_owing} still owe an answer", unit: :count},
    "transport_short" => %{up: "When %n people still need a ride", down: "When fewer than %n still need a ride", body: "${transport_short} still need a ride", unit: :count},
    "transport_need" => %{up: "When %n people need a ride", down: "When fewer than %n need a ride", body: "${transport_need} need a ride", unit: :count},
    # AUTOMATIONS (Sep 25 2026): the RSVP's own need choices, counted.
    "dietary_needs" => %{up: "When %n people have a food need", down: "If fewer than %n have a food need", body: "${dietary_needs} people have a food need", unit: :count},
    "access_needs" => %{up: "When %n people have an access need", down: "If fewer than %n have an access need", body: "${access_needs} people have an access need", unit: :count},
    "in_room" => %{up: "When %n are coming in person", down: "If fewer than %n are coming in person", body: "${in_room} coming in person", unit: :count},
    "on_link" => %{up: "When %n are joining online", down: "If fewer than %n are joining online", body: "${on_link} joining online", unit: :count},
    "rain_chance" => %{up: "If the chance of rain goes over %n%", down: "If the chance of rain drops under %n%", body: "Chance of rain: ${rain_chance}%", unit: :level},
    "high_temp" => %{up: "If it gets hotter than %n°", down: "If the high stays under %n°", body: "High of ${high_temp}°", unit: :level},
    "low_temp" => %{up: "If the low stays above %n°", down: "If it gets colder than %n°", body: "Low of ${low_temp}°", unit: :level},
    "outcome_pct" => %{up: "When you reach %n% of your goal", down: "If you fall under %n% of your goal", body: "${outcome_pct}% of your goal", unit: :level},
    "outcome_met" => %{yes: "When the goal is met", no: "If the goal stops being met", body: "Your goal is met", unit: :bool},
    "rsvp_open" => %{yes: "When RSVPs open", no: "When RSVPs close", body: "RSVPs changed", unit: :bool},
    "announced_pending" => %{yes: "When there's a change guests haven't been told", no: "When guests have been told the latest", body: "Guests haven't been told a change", unit: :bool},
    "cancelled" => %{yes: "If the event is called off", no: "If the event is back on", body: "The event was called off", unit: :bool}
  }

  # Special cases a table template would say badly.
  @exact %{
    {"not_responded", 0} => "When everyone has answered",
    {"open_claims", 0} => "When the bring list is full",
    {"spots_left", 0} => "When the event is full"
  }

  @lists %{
    "answered_names" => :person,
    "going_names" => :person,
    "claimed_item_names" => :item,
    "open_item_names" => :item,
    # A need someone picked on the RSVP ("Nut allergy") – a label, never a
    # person. Checked against the RSVP's own list, not only the ones picked
    # so far, so "when anyone picks nut allergy" can be set before anyone has.
    "need_names" => :need
  }

  # What a `change` may do to the page's own values – the automation router's
  # effect vocabulary, grounded by the same `AutomationRouter.build_effect/3`.
  @change_effects ~w(set_value increment decrement toggle clear run_action)

  @anchors ~w(start end day)
  @ops ~w(gte gt lte lt eq)
  @weekdays ~w(monday tuesday wednesday thursday friday saturday sunday)

  # ── the contract, read ──────────────────────────────────────────────────────

  def kinds, do: @kinds
  def count_facts, do: @count_facts |> Map.keys() |> Enum.sort()
  def lists, do: @lists |> Map.keys() |> Enum.sort()
  def grace_hours, do: @grace_hours

  @doc """
  Every fact a shape can compile against, for the parity test: each must be a
  key `EventFacts` really publishes, or the rule would compare against nil
  forever.
  """
  def facts_read do
    Enum.uniq(count_facts() ++ lists() ++ ~w(hours_to_start hours_to_end hours_to_day hours_since_end hours_since_day local_day))
  end

  # ── the model's half: read a sentence into ONE shape ────────────────────────

  @doc """
  One model call: the host's sentence → a shape map. `ctx` is
  `EventFacts.preview_context/3`. `opts[:tool_call]` replaces
  `Autogenesis.AI.tool_call/4` (tests never reach a model). `opts[:current]`
  is an existing alert's shape when the sentence is a CHANGE to it.
  """
  def read(sentence, ctx, opts \\ []) when is_binary(sentence) do
    # `||`, not a Keyword default: `Watch.preview/4` always passes the key, and
    # outside a test its value is nil – which a default does not replace. Every
    # alert a host wrote on the desk failed here, before any model was asked
    # (WALK-LOG journey 3).
    call = Keyword.get(opts, :tool_call) || (&Autogenesis.AI.tool_call/4)

    case call.(system_prompt(), user_message(sentence, ctx, opts[:current]), tool(), []) do
      {:ok, shape, _usage} when is_map(shape) -> {:ok, shape}
      {:ok, shape} when is_map(shape) -> {:ok, shape}
      other ->
        Logger.warning("EventAlert.read got #{inspect(other)}")
        {:error, "Mimi couldn't read that just now. Try again in a moment."}
    end
  rescue
    e ->
      Logger.warning("EventAlert.read raised: " <> Exception.format(:error, e, __STACKTRACE__))
      {:error, "Mimi couldn't read that just now. Try again in a moment."}
  end

  @doc "The system prompt, rendered from the tables."
  def system_prompt do
    facts =
      Enum.map_join(count_facts(), "\n", fn f ->
        m = @count_facts[f]
        "      #{f} — #{String.replace(Map.get(m, :up) || Map.get(m, :yes), "%n", "N")}"
      end)

    """
    You read a host's request about THEIR OWN EVENT into ONE alert shape. You
    never write what the host reads; the platform does, from the shape.

    An alert always TELLS THE HOST who asked. When the host asks for more, it
    can also, when it happens: close or reopen RSVPs ("then"), change one of
    the page's own values ("change"), change what the page shows ("edit"),
    and tell everyone on the event ("tell_everyone"). Fill only what they
    asked for. It can never move the date or message SOME people rather than
    everyone: for a message to particular guests, set speaks_to_guests: true
    and nothing else. For moving the date, read the trigger as usual and put
    the move in the host's note – the alert tells them, and they move it:
    "if it rains, move it to Sunday" → count rain_chance gt 60, note "move it
    to Sunday".

    KINDS — pick one:
    #{Enum.map_join(Enum.sort(@kinds), "\n", fn {k, v} -> "  #{k}: #{v}" end)}
      none: anything else — the page's own data, an outside feed (a team's
        score, a price), a repeating schedule ("every Monday"). Another route
        handles those; do not force them into a kind.

    count — fact + op (gte gt lte lt eq) + value. The facts:
    #{facts}
      Yes/no facts (outcome_met, rsvp_open, announced_pending, cancelled) take
      op eq with value true or false.
      "when 20 people RSVP" → going gte 20.  "when only 3 spots are left" →
      spots_left lte 3.  "when everyone has answered" → not_responded eq 0.
      "if rain goes over 60%" → rain_chance gt 60.  "if we drop below 25" →
      going lt 25.

    time — anchor + offset:
      anchor "start" or "end" with offset_hours (negative = before, positive
      = after): "2 hours before it starts" → start, -2.  "an hour after it
      ends" → end, 1.  "when it starts" → start, 0.
      anchor "day" with offset_days and at ("HH:MM", 24h) for day-shaped
      phrases: "the night before" → -1, "18:00".  "the morning of" → 0,
      "09:00".  "the morning after" → 1, "09:00".  "a week out" → -7, "09:00".
      "the day after" → 1, "10:00".

    still — by + condition. by is ONE of {"weekday": "friday"},
    {"date": "YYYY-MM-DD"}, {"days_before": 3}; optional at ("HH:MM", default
    09:00). condition is a count shape ({"kind": "count", fact, op, value})
    or a named shape ({"kind": "named", list, value}).
      "if turkey is still unclaimed by Friday" → by {"weekday":"friday"},
      condition {"kind":"named","list":"open_item_names","value":"turkey"}.
      "if fewer than 10 are going 3 days before" → by {"days_before":3},
      condition {"kind":"count","fact":"going","op":"lt","value":10}.

    named — list + value:
      answered_names ("when Sam answers"), going_names ("when Sam says
      yes"), claimed_item_names ("when someone takes the ice", "when turkey
      is claimed"), open_item_names ("if the ice frees up again"),
      need_names ("when anyone picks nut allergy", "if someone is
      vegetarian" – the needs guests choose on the RSVP).
      value is the person, item or need exactly as the host wrote it.

    note — the host's own reminder words, when there are any beyond the
    trigger: "the morning after, remind me to send the photos" → note "send
    the photos". Never restate the trigger in the note.

    then — only when the host asked for the event to change: "when 30 say
    yes, close RSVPs" → count going gte 30, then rsvp_close.

    change — only when the host asked for one of the page's own values to
    change: {"effect": "set_value", "target": one of PAGE VALUES, "value":
    …}, or "increment" / "decrement" with "amount", "toggle", "clear"; or
    {"effect": "run_action", "action_ref": one of PAGE ACTIONS}. Never
    invent a name that is not listed.

    edit — when the host asked for what the page SHOWS to change: its words,
    a block's look, showing, hiding or moving a block, or adding one. One
    sentence in their words: "when we're full, change the header to We're
    full!" → edit "change the header to We're full!". "hide the bring list"
    → edit "hide the bring list". Two or more SEPARATE changes go one per
    line, each whole on its own: "hide the countdown and change the title
    to We're full!" → edit "hide the countdown" and "change the title to
    We're full!" on two lines.

    tell_everyone — when the host asked for everyone on the event to be
    told: the exact words to send, short and warm, in the host's voice.
    "when the bring list is full, tell everyone" → "The bring list is full –
    thank you all!".

    needs_judgment — true when telling whether it happened would mean
    reading or judging what someone wrote, said or posted, every time ("if
    someone mentions an allergy", "when a guest sounds upset", "if the
    photos look good"). A count, a clock, a name or an item settles every
    kind above; a request that needs that judgment instead is
    needs_judgment: true with kind "none" and nothing else – the judgment
    decides it, not the kind, so never read it as another route's "none".
    """
  end

  @doc """
  The one refusal for a request whose trigger would need a model to judge it
  each time it fires. The engine reads a sentence ONCE, at setup, and fires
  on facts after that; a fresh judgment per fire is a cost that grows with
  every guest and every look, so it is not offered at all. Shared with
  `AutomationRouter`, so the host hears the same words whichever reader
  caught it.
  """
  def too_complex, do: "That's a complex request Mimi can't set up yet."

  defp user_message(sentence, ctx, current) do
    now = Map.get(ctx, :now)

    lines = [
      "TODAY (the host's day): #{now && Calendar.strftime(now, "%A %Y-%m-%d %H:%M")}",
      "EVENT: #{Map.get(ctx, :title) || "(untitled)"}",
      "TIME SHAPE: #{Map.get(ctx, :lifecycle) || "unknown"}",
      "NEXT DATE: #{Map.get(ctx, :next_date) || "none"}",
      "STARTS: #{Map.get(ctx, :start_time) || "no start time"}  ENDS: #{Map.get(ctx, :end_time) || "no end time"}",
      "PEOPLE: #{ctx |> Map.get(:people, []) |> Enum.take(40) |> Enum.join(", ") |> blank("nobody yet")}",
      "BRING LIST: #{ctx |> Map.get(:items, []) |> Enum.take(40) |> Enum.join(", ") |> blank("none")}",
      lists_line(ctx),
      "NEEDS ON THE RSVP: #{need_vocabulary() |> Enum.join(", ")}",
      "PAGE VALUES: #{ctx |> page_values() |> Enum.take(60) |> Enum.join(", ") |> blank("none")}",
      "PAGE ACTIONS: #{ctx |> page_actions() |> Enum.take(60) |> Enum.join(", ") |> blank("none")}"
    ]

    lines = Enum.reject(lines, &is_nil/1)

    change =
      case current do
        %{} = shape when map_size(shape) > 0 ->
          "\nTHE HOST IS CHANGING THIS ALERT: #{Jason.encode!(shape)}\nKeep everything they did not ask to change.\n"

        # An alert made before shapes existed: all there is to go on is what
        # it says, so the change is read against that sentence.
        text when is_binary(text) and text != "" ->
          "\nTHE HOST IS CHANGING AN ALERT THAT SAYS: #{text}\nKeep everything they did not ask to change.\n"

        _ ->
          ""
      end

    Enum.join(lines, "\n") <> "\n" <> change <> "\nREQUEST: " <> sentence
  end

  defp blank("", fallback), do: fallback
  defp blank(s, _), do: s

  # The needs a guest can pick on the RSVP, as it labels them.
  defp need_vocabulary do
    (Autogenesis.Needs.dietary() ++ Autogenesis.Needs.access())
    |> Enum.uniq()
    |> Enum.reject(&(&1 == "other"))
    |> Enum.map(&Autogenesis.Needs.label/1)
  end

  # The page's own values and actions, for a `change`. A content seed
  # (`_c3`) is words on the page, which is what `edit` is for.
  defp page_values(ctx) do
    case Map.get(ctx, :ast) do
      %{"state" => %{} = state} -> state |> Map.keys() |> Enum.map(&to_string/1) |> Enum.reject(&String.starts_with?(&1, "_")) |> Enum.sort()
      _ -> []
    end
  end

  defp page_actions(ctx) do
    case Map.get(ctx, :ast) do
      %{"actions" => %{} = actions} -> actions |> Map.keys() |> Enum.map(&to_string/1) |> Enum.reject(&String.starts_with?(&1, "auto_")) |> Enum.sort()
      _ -> []
    end
  end

  # SEVERAL LISTS (owner, Sep 30 2026): a page may have a dish list, a
  # carpool and a shift rota, and "when 2 spots are left" means one of them.
  @on_doc "open_claims / claimed_items on an event with several LISTS: the list's name exactly as LISTS gives it. Leave it out to count every list together."

  @claim_facts ~w(open_claims claimed_items)

  # The lists by name, when there is more than one to tell apart.
  defp lists_line(ctx) do
    case Map.get(ctx, :lists, %{}) do
      lists when map_size(lists) > 1 ->
        "LISTS (this event has several – for open_claims / claimed_items, name the one meant in \"on\"): " <>
          (lists |> Map.values() |> Enum.map_join(" | ", &("\"" <> &1 <> "\"")))

      _ ->
        nil
    end
  end

  # Which list a claim count watches: {:ok, shape} with "on" (the source) and
  # "on_name", or "across" when several are counted together; an unknown name
  # is refused with the names there are.
  defp resolve_on(%{"fact" => f} = s, ctx) when f in @claim_facts do
    lists = Map.get(ctx, :lists, %{})
    asked = s["on"]

    match =
      is_binary(asked) &&
        Enum.find(lists, fn {src, name} ->
          String.downcase(String.trim(asked)) in [String.downcase(name), String.downcase(src)]
        end)

    cond do
      match -> {:ok, Map.merge(s, %{"on" => elem(match, 0), "on_name" => elem(match, 1)})}
      # ONE list reads exactly as before – except "When the bring list is
      # full", which names the list it means: a shift rota was read back as
      # "the bring list" (automation test, Sep 30 2026). `list_name` words
      # that one sentence and scopes nothing.
      map_size(lists) == 1 ->
        [{_src, name}] = Map.to_list(lists)
        base = Map.drop(s, ["on", "on_name", "across"])
        {:ok, if(is_binary(name) and String.trim(name) != "", do: Map.put(base, "list_name", name), else: base)}

      map_size(lists) == 0 -> {:ok, Map.drop(s, ["on", "on_name", "across"])}
      is_binary(asked) and String.trim(asked) != "" ->
        {:error, "I don't see a list called \"#{asked}\". This event's lists: #{lists |> Map.values() |> Enum.join(", ")}."}
      true -> {:ok, s |> Map.drop(["on", "on_name"]) |> Map.put("across", true)}
    end
  end

  defp resolve_on(s, _ctx), do: {:ok, Map.drop(s, ["on", "on_name", "across"])}

  # " on “Carpool”", " across all your lists", or nothing.
  defp list_suffix(%{"on_name" => name}) when is_binary(name), do: " on #{q(name)}"
  defp list_suffix(%{"across" => true}), do: " across all your lists"
  defp list_suffix(_), do: ""

  @doc "The tool the model fills, rendered from the tables."
  def tool do
    condition = %{
      type: "object",
      properties: %{
        kind: %{type: "string", enum: ["count", "named"]},
        fact: %{type: "string", enum: count_facts()},
        op: %{type: "string", enum: @ops},
        value: %{},
        list: %{type: "string", enum: lists()},
        on: %{type: "string", description: @on_doc}
      }
    }

    %{
      name: "event_alert",
      description: "The one alert shape this request fits.",
      input_schema: %{
        type: "object",
        properties: %{
          kind: %{type: "string", enum: Map.keys(@kinds) ++ ["none"]},
          fact: %{type: "string", enum: count_facts()},
          op: %{type: "string", enum: @ops},
          value: %{description: "A number, true/false, or a person/item name."},
          on: %{type: "string", description: @on_doc},
          anchor: %{type: "string", enum: @anchors},
          offset_hours: %{type: "number"},
          offset_days: %{type: "integer"},
          at: %{type: "string", description: "HH:MM, 24-hour."},
          by: %{
            type: "object",
            properties: %{
              weekday: %{type: "string", enum: @weekdays},
              date: %{type: "string"},
              days_before: %{type: "integer"}
            }
          },
          condition: condition,
          list: %{type: "string", enum: lists()},
          note: %{type: "string"},
          then: %{type: "string", enum: Autogenesis.Manager.alert_verbs()},
          change: %{
            type: "object",
            properties: %{
              effect: %{type: "string", enum: @change_effects},
              target: %{type: "string", description: "A name from PAGE VALUES."},
              value: %{},
              amount: %{type: "integer"},
              action_ref: %{type: "string", description: "A name from PAGE ACTIONS."},
              action_args: %{}
            }
          },
          edit: %{type: "string", description: "What should change on the page, in the host's words – separate changes one per line."},
          tell_everyone: %{type: "string", description: "The exact words everyone on the event gets."},
          speaks_to_guests: %{type: "boolean"},
          needs_judgment: %{type: "boolean"}
        },
        required: ["kind"]
      }
    }
  end

  # ── the platform's half: validate, compile, say ─────────────────────────────

  @doc """
  Check a shape against the table and THIS event, and compile it.

    * `{:ok, preview}` — `%{kind, shape, sentence, detail, attrs, matched_now,
      can_act}`; `attrs` are rule attrs WITHOUT user, build or channels.
    * `:none` — not an event pattern; the general route handles it.
    * `{:error, sentence}` — refused, in words the host can act on.
  """
  def preview(shape, ctx) when is_map(shape) and is_map(ctx) do
    shape = normalize(shape)

    cond do
      # First: a request that needs judging every time it fires is refused
      # whatever else the model filled in beside the flag.
      shape["needs_judgment"] == true ->
        {:error, too_complex()}

      shape["speaks_to_guests"] == true ->
        {:error,
         "An alert only ever tells you. To message guests, use Messages – or let Mimi remind them from Autopilot on the desk."}

      shape["kind"] == "none" ->
        :none

      true ->
        with {:ok, shape} <- check(shape, ctx),
             {:ok, clauses} <- clauses(shape, ctx) do
          build(shape, clauses, ctx)
        end
    end
  end

  def preview(_, _), do: {:error, "Mimi couldn't read that. Try saying it another way."}

  defp build(shape, clauses, ctx) do
    facts = Map.get(ctx, :facts, %{})
    matched_now = Trigger.fires?(clauses, "and", %{"event" => facts})

    with :ok <- not_passed(shape, ctx, matched_now),
         {:ok, actions} <- effects(shape, ctx) do
      sentence = sentence(shape, ctx)

      {:ok,
       %{
         kind: shape["kind"],
         shape: shape,
         sentence: sentence,
         detail: detail(shape, ctx, matched_now),
         matched_now: matched_now,
         # A time alert inside its window is the moment itself: it should fire
         # on the next look, so it is stored as NOT yet matched. Anything else
         # already true is stored matched, and the preview said so (§7 R4).
         last_matched: matched_now and shape["kind"] != "time",
         # Does it DO anything beyond telling the host.
         can_act: actions != [],
         # The one act the event's "Let it close or reopen RSVPs" governs.
         rsvp_act: is_binary(shape["then"]),
         # What the caller must show before the tap: the words everyone gets,
         # and the page change still to be worked out (`AutomationEdit.plan`).
         words: shape["tell_everyone"],
         edit: shape["edit"],
         attrs: %{
           "topic" => EventFacts.topic(),
           "trigger_clauses" => clauses,
           "trigger_combinator" => "and",
           "target_state_key" => "event",
           "poll_interval_minutes" => if(shape["kind"] in ["time", "still"], do: 5, else: 15),
           "display_text" => sentence,
           "message_template" => body(shape),
           "on_fire_actions" => actions,
           "shape" => shape
         }
       }}
    end
  end

  # ── normalize: the model's loose output → the one shape ─────────────────────

  @doc false
  def normalize(shape) do
    shape = for {k, v} <- shape, into: %{}, do: {to_string(k), v}

    shape
    # "on": which list a claim count watches (several lists, Sep 30 2026) –
    # its name and "across" are worked out again by `check/2`, never kept.
    |> Map.take(~w(kind fact op value on anchor offset_hours offset_days at by condition list note then change edit tell_everyone speaks_to_guests needs_judgment))
    |> Map.update("note", nil, &clean_note/1)
    |> Map.update("edit", nil, &clean_words(&1, 300))
    |> Map.update("tell_everyone", nil, &clean_words(&1, 400))
    |> Map.update("change", nil, fn
      %{} = c -> for({k, v} <- c, into: %{}, do: {to_string(k), v}) |> Map.take(~w(effect target value amount action_ref action_args))
      _ -> nil
    end)
    |> Map.update("condition", nil, fn
      %{} = c -> c |> normalize() |> Map.drop(~w(note then change edit tell_everyone condition by))
      _ -> nil
    end)
    |> Enum.reject(fn {_, v} -> is_nil(v) or v == "" end)
    |> Map.new()
  end

  defp clean_note(n) when is_binary(n) do
    case n |> String.trim() |> String.trim_trailing(".") |> String.slice(0, 120) do
      "" -> nil
      s -> s
    end
  end

  defp clean_note(_), do: nil

  defp clean_words(s, max) when is_binary(s) do
    case s |> String.trim() |> String.slice(0, max) do
      "" -> nil
      t -> t
    end
  end

  defp clean_words(_, _), do: nil

  # ── check: against the table and the event ──────────────────────────────────

  defp check(%{"kind" => "count"} = s, ctx), do: check_count(s, ctx)
  defp check(%{"kind" => "named"} = s, ctx), do: check_named(s, ctx)

  defp check(%{"kind" => "time", "anchor" => anchor} = s, ctx) when anchor in @anchors do
    cond do
      Map.get(ctx, :next_date) == nil and last_date(ctx) == nil ->
        {:error, "This event has no date yet, so there's no #{quote_when(s)} to watch. Set the date first."}

      anchor == "start" and clock(Map.get(ctx, :start_time)) == nil ->
        {:error, "This event has no start time yet. Add one in the details, or ask for a day instead – \"the night before\"."}

      anchor == "end" and clock(Map.get(ctx, :end_time)) == nil ->
        {:error, "This event has no end time yet. Add one in the details, or ask for \"the morning after\"."}

      anchor == "day" and clock(s["at"] || @default_morning) == nil ->
        {:error, "Mimi couldn't tell what time of day you meant."}

      anchor == "day" and not is_integer(s["offset_days"]) ->
        {:error, "Mimi couldn't tell which day you meant."}

      anchor != "day" and not is_number(s["offset_hours"]) ->
        {:error, "Mimi couldn't tell how long before or after you meant."}

      true ->
        {:ok, s |> put_default_at()}
    end
  end

  defp check(%{"kind" => "still", "condition" => %{"kind" => ck} = c, "by" => %{} = by} = s, ctx)
       when ck in ["count", "named"] do
    with {:ok, c} <- check(c, ctx),
         {:ok, by} <- check_by(by, ctx, s["at"]) do
      {:ok, s |> Map.put("condition", c) |> Map.put("by", by) |> put_default_at()}
    end
  end

  defp check(%{"kind" => "still"}, _ctx),
    do: {:error, "Mimi couldn't tell what should still be true, or by when."}

  defp check(_, _), do: {:error, "Mimi couldn't read that as an alert. Try saying it another way."}

  defp put_default_at(%{"anchor" => a} = s) when a in ["start", "end"], do: Map.delete(s, "at")
  defp put_default_at(s), do: Map.put_new(s, "at", @default_morning)

  defp check_count(%{"fact" => fact, "op" => op} = s, ctx) do
    meta = @count_facts[fact]
    value = number_or_bool(s["value"])
    facts = Map.get(ctx, :facts, %{})

    cond do
      meta == nil ->
        {:error, "Mimi can't watch that number on this event."}

      op not in @ops ->
        {:error, "Mimi couldn't tell which way that number should go."}

      meta.unit == :bool and not is_boolean(value) ->
        {:ok, Map.merge(s, %{"op" => "eq", "value" => true})}

      meta.unit == :bool ->
        {:ok, Map.merge(s, %{"op" => "eq", "value" => value})}

      not is_number(value) ->
        {:error, "Mimi needs a number for that – \"when 20 people are going\"."}

      fact == "spots_left" and is_nil(Map.get(facts, "capacity")) and Map.has_key?(facts, "capacity") ->
        {:error, "This event has no limit on spots, so there's nothing to count down. Set a capacity in the details first."}

      fact in ~w(open_claims claimed_items) and Map.get(ctx, :items, []) == [] ->
        {:error, "This event has no bring list, so there's nothing to count."}

      true ->
        resolve_on(Map.put(s, "value", value), ctx)
    end
  end

  defp check_count(_, _), do: {:error, "Mimi couldn't tell which number to watch."}

  defp check_named(%{"list" => list, "value" => value} = s, ctx) when is_binary(value) do
    case @lists[list] do
      :person ->
        resolve(s, value, Map.get(ctx, :people, []), fn
          [] -> "Nobody has joined this event yet, so there's no one to watch for by name."
          names -> "I don't see \"#{value}\" on this event. People here: #{sample(names)}."
        end)

      :item ->
        resolve(s, value, Map.get(ctx, :items, []), fn
          [] -> "This event has no bring list, so there's no \"#{value}\" to watch."
          items -> "There's no \"#{value}\" on the bring list. It has: #{sample(items)}."
        end)

      :need ->
        resolve(s, value, need_vocabulary(), fn needs ->
          "Mimi can watch the needs guests pick on the RSVP: #{sample(needs)}."
        end)

      nil ->
        {:error, "Mimi couldn't tell what to watch for."}
    end
  end

  defp check_named(_, _), do: {:error, "Mimi couldn't tell who or what to watch for."}

  # Exact (ignoring case and spaces), then one unambiguous close match —
  # "sam" is "Sam", "the ice" is "Ice", "turky" is "Turkey".
  defp resolve(s, value, known, refusal) do
    want = key(value)

    case Enum.find(known, &(key(&1) == want)) do
      nil ->
        close =
          known
          |> Enum.map(&{&1, String.jaro_distance(key(&1), want)})
          |> Enum.filter(fn {_, d} -> d >= 0.88 end)

        case close do
          [{hit, _}] -> {:ok, Map.put(s, "value", hit)}
          _ -> {:error, refusal.(known)}
        end

      hit ->
        {:ok, Map.put(s, "value", hit)}
    end
  end

  defp key(s), do: s |> to_string() |> String.downcase() |> String.replace(~r/^(the|a|an|some)\s+/, "") |> String.trim()

  defp sample(list) do
    {shown, rest} = Enum.split(list, 6)
    Enum.join(shown, ", ") <> if(rest == [], do: "", else: " and #{length(rest)} more")
  end

  defp check_by(%{"days_before" => n} = by, ctx, _at) when is_integer(n) and n >= 0 do
    if Map.get(ctx, :next_date),
      do: {:ok, Map.take(by, ["days_before"])},
      else: {:error, "This event has no date yet, so there's no \"#{n} days before\" to count from."}
  end

  defp check_by(by, ctx, at) do
    now = Map.get(ctx, :now)
    today = NaiveDateTime.to_date(now)

    day =
      cond do
        is_binary(by["weekday"]) -> next_weekday(today, by["weekday"]) |> past_today(now, at)
        is_binary(by["date"]) -> Autogenesis.Occurrence.date_of(by["date"])
        true -> nil
      end

    next = Map.get(ctx, :next_date)

    cond do
      day == nil ->
        {:error, "Mimi couldn't tell which day you meant."}

      Date.compare(day, today) == :lt ->
        {:error, "#{fmt_day(day)} has already passed."}

      next && Date.compare(day, next) == :gt ->
        {:error, "#{fmt_day(day)} is after the event (#{fmt_day(next)}). Pick a day before it."}

      true ->
        {:ok, %{"date" => Date.to_iso8601(day)}}
    end
  end

  # "By Friday", said on a Friday after its hour, means NEXT Friday: today's
  # moment is gone, and reading it as today stores the alert as already true,
  # so it would never fire.
  defp past_today(%Date{} = day, now, at) do
    moment = NaiveDateTime.new!(day, clock(at || @default_morning) || ~T[09:00:00])
    if NaiveDateTime.compare(moment, now) == :gt, do: day, else: Date.add(day, 7)
  end

  defp past_today(day, _now, _at), do: day

  defp next_weekday(today, name) do
    case Enum.find_index(@weekdays, &(&1 == String.downcase(name))) do
      nil ->
        nil

      i ->
        want = i + 1
        Date.add(today, rem(want - Date.day_of_week(today) + 7, 7))
    end
  end

  # ── compile: shape → clauses ────────────────────────────────────────────────

  defp clauses(%{"kind" => "count"} = s, _ctx), do: {:ok, [count_clause(s)]}
  defp clauses(%{"kind" => "named"} = s, _ctx), do: {:ok, [named_clause(s)]}

  defp clauses(%{"kind" => "time"} = s, _ctx), do: {:ok, window(s)}

  defp clauses(%{"kind" => "still", "condition" => c, "by" => by} = s, ctx) do
    condition = if c["kind"] == "count", do: count_clause(c), else: named_clause(c)
    at_h = at_hours(s["at"])

    when_clauses =
      case by do
        %{"days_before" => n} ->
          [clause("hours_to_day", "lte", round2(n * 24 - at_h))]

        %{"date" => iso} ->
          day = Autogenesis.Occurrence.date_of(iso)
          [clause("local_day", "gte", round2(Date.diff(day, ~D[1970-01-01]) + at_h / 24))]
      end

    # Bounded by the end of the event's day when it has one: after the event,
    # "still unclaimed" is not a question anyone needs answered. MULTIDAY:
    # the end of its LAST day – `hours_to_day` counts to the first day's
    # midnight, so a three-day event's bound is 72 hours past it.
    bound =
      case Map.get(ctx, :next_date) do
        %Date{} = first ->
          days =
            case Map.get(ctx, :last_day) do
              %Date{} = last -> max(Date.diff(last, first) + 1, 1)
              _ -> 1
            end

          [clause("hours_to_day", "gt", -24 * days)]

        _ ->
          []
      end

    {:ok, when_clauses ++ bound ++ [condition]}
  end

  # One list's count lives under the event facts' "lists" (EventFacts).
  defp count_clause(%{"fact" => f, "op" => op, "value" => v, "on" => src}) when is_binary(src),
    do: clause("lists.#{src}.#{f}", op, v)

  defp count_clause(%{"fact" => f, "op" => op, "value" => v}), do: clause(f, op, v)
  defp named_clause(%{"list" => l, "value" => v}), do: clause(l, "has", v)

  defp clause(fact, op, right), do: %{"op" => op, "left" => "$state.event.#{fact}", "right" => right}

  # A time alert matches inside [moment, moment + grace). The rolling facts
  # (hours_to_*) count DOWN toward the moment; the since facts count UP from it.
  defp window(%{"anchor" => "day", "offset_days" => d} = s) do
    h = at_hours(s["at"])

    if d <= 0 do
      down("hours_to_day", round2(-(d * 24 + h)))
    else
      up("hours_since_day", round2((d - 1) * 24 + h))
    end
  end

  defp window(%{"anchor" => "start", "offset_hours" => o}), do: down("hours_to_start", round2(-o))

  defp window(%{"anchor" => "end", "offset_hours" => o}) when o <= 0, do: down("hours_to_end", round2(-o))
  defp window(%{"anchor" => "end", "offset_hours" => o}), do: up("hours_since_end", round2(o))

  defp down(fact, v), do: [clause(fact, "lte", v), clause(fact, "gt", round2(v - @grace_hours))]
  defp up(fact, v), do: [clause(fact, "gte", v), clause(fact, "lt", round2(v + @grace_hours))]

  defp on_fire(%{"then" => verb}) when is_binary(verb) do
    if Autogenesis.Manager.alert_verb?(verb), do: [%{"type" => "event_action", "verb" => verb}], else: []
  end

  defp on_fire(_), do: []

  # EVERYTHING IT DOES WHEN IT FIRES, beyond telling the host. A change to a
  # page value is grounded against THIS page by the automation router's own
  # effect vocabulary, so it refuses (in words) exactly what a schedule would;
  # a page edit is left as its intent, for `AutomationEdit.plan/3` to work
  # out before the tap; words for everyone ride verbatim, signed Mimi.
  defp effects(shape, ctx) do
    ast = Map.get(ctx, :ast) || %{}

    with {:ok, change} <- change_effect(shape["change"], ast),
         {:ok, everyone} <- everyone_effect(shape["tell_everyone"], ast) do
      edit = if is_binary(shape["edit"]), do: [%{"type" => "page_edit", "intent" => shape["edit"]}], else: []
      {:ok, on_fire(shape) ++ change ++ everyone ++ edit}
    end
  end

  defp change_effect(nil, _ast), do: {:ok, []}

  defp change_effect(%{"effect" => e} = change, ast) when e in @change_effects do
    case Autogenesis.AutomationRouter.build_effect(ast, change) do
      {:ok, action} -> {:ok, [action]}
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Mimi couldn't tell what on the page should change."}
    end
  end

  defp change_effect(_, _ast), do: {:error, "Mimi couldn't tell what on the page should change."}

  defp everyone_effect(words, ast) when is_binary(words) do
    case Autogenesis.AutomationRouter.build_effect(ast, %{"effect" => "notify_all", "message" => words}) do
      {:ok, action} -> {:ok, [action]}
      _ -> {:error, "Mimi couldn't read the words to send everyone."}
    end
  end

  defp everyone_effect(_, _ast), do: {:ok, []}

  # ── a moment already gone (§7 R4) ───────────────────────────────────────────

  # A dated event's time alert whose window has closed will never fire again —
  # say so instead of saving a dead rule. A recurring event's next occurrence
  # brings it round again, so it is accepted.
  defp not_passed(%{"kind" => "time"} = s, ctx, false) do
    if Map.get(ctx, :lifecycle) != "recurring" do
      case moment(s, ctx) do
        %NaiveDateTime{} = at ->
          if NaiveDateTime.compare(NaiveDateTime.add(at, @grace_hours * 3600), Map.get(ctx, :now)) != :gt,
            do: {:error, "#{String.capitalize(quote_when(s, false))} has already passed."},
            else: :ok

        _ ->
          :ok
      end
    else
      :ok
    end
  end

  defp not_passed(_, _, _), do: :ok

  # The moment a time shape names, on the event's next (or, for an after-kind
  # on a dated event, its only) date.
  defp moment(%{"anchor" => anchor} = s, ctx) do
    day = Map.get(ctx, :next_date) || last_date(ctx)
    build = %{start_time: Map.get(ctx, :start_time), end_time: Map.get(ctx, :end_time)}

    case {anchor, day} do
      {_, nil} ->
        nil

      {"day", day} ->
        NaiveDateTime.new!(Date.add(day, s["offset_days"]), clock(s["at"]) || ~T[09:00:00])

      {"start", day} ->
        NaiveDateTime.add(EventFacts.start_moment(build, day), round(s["offset_hours"] * 3600))

      # MULTIDAY-PLAN §2: an event that runs several days ends on its LAST
      # day (`ctx.last_day`, from `EventFacts.preview_context/3`).
      {"end", day} ->
        NaiveDateTime.add(EventFacts.end_moment(build, Map.get(ctx, :last_day) || day), round(s["offset_hours"] * 3600))
    end
  end

  defp last_date(ctx) do
    case Map.get(ctx, :lifecycle) do
      "dated" -> Map.get(ctx, :next_date)
      _ -> nil
    end
  end

  # ── say it ──────────────────────────────────────────────────────────────────

  @doc """
  The one sentence. En dashes; no date inside it (that is `detail`), so a
  moved date never leaves a stale title behind.
  """
  def sentence(shape, ctx \\ %{})

  def sentence(%{"kind" => kind} = s, ctx) do
    base =
      case kind do
        "count" -> count_sentence(s)
        "named" -> named_sentence(s)
        "time" -> time_sentence(s, ctx)
        "still" -> still_sentence(s, ctx)
      end

    base
    |> with_note(s["note"])
    |> with_then(s["then"])
    |> with_change(s["change"])
    |> with_edit(s["edit"])
    |> with_everyone(s["tell_everyone"])
  end

  # What else it does, in the platform's words – the model's own sentences
  # (the edit, the words for everyone) are shown beside this, never inside it.
  defp with_change(base, %{"effect" => e} = c) do
    t = c |> Map.get("target", c["action_ref"]) |> to_string() |> String.replace(["_", "-"], " ") |> String.trim()

    phrase =
      case e do
        "set_value" -> "set #{t}"
        "increment" -> "add #{c["amount"] || 1} to #{t}"
        "decrement" -> "take #{c["amount"] || 1} off #{t}"
        "toggle" -> "switch #{t}"
        "clear" -> "clear #{t}"
        "run_action" -> t
        _ -> nil
      end

    if phrase && phrase != "", do: base <> ", " <> phrase, else: base
  end

  defp with_change(base, _), do: base

  defp with_edit(base, e) when is_binary(e), do: base <> ", change the page"
  defp with_edit(base, _), do: base

  defp with_everyone(base, w) when is_binary(w), do: base <> ", tell everyone"
  defp with_everyone(base, _), do: base

  defp with_note(base, nil), do: base
  defp with_note(base, note), do: "#{base} – #{note}"

  defp with_then(base, "rsvp_close"), do: base <> ", close RSVPs"
  defp with_then(base, "rsvp_open"), do: base <> ", reopen RSVPs"
  defp with_then(base, _), do: base

  defp count_sentence(%{"fact" => f} = s) when f in @claim_facts do
    base = count_sentence_base(s)

    cond do
      # "When the bring list is full" names its list outright.
      base == @exact[{"open_claims", 0}] and is_binary(s["on_name"] || s["list_name"]) ->
        "When #{q(s["on_name"] || s["list_name"])} is full"

      true ->
        base = if Map.has_key?(s, "on_name"), do: String.replace(base, "bring-list ", ""), else: base
        base <> list_suffix(s)
    end
  end

  defp count_sentence(s), do: count_sentence_base(s)

  defp count_sentence_base(%{"fact" => f, "op" => op, "value" => v}) do
    meta = @count_facts[f]

    cond do
      meta.unit == :bool ->
        if v == false, do: meta.no, else: meta.yes

      f == "not_responded" and {op, trunc_num(v)} in [{"gt", 0}, {"gte", 1}] ->
        "When anyone still hasn't answered"

      Map.has_key?(@exact, {f, trunc_num(v)}) and op in ["eq", "lte", "lt"] and
          (op != "lt" or trunc_num(v) > 0) ->
        @exact[{f, trunc_num(v)}]

      true ->
        n = trunc_num(v)

        {template, n} =
          case {op, meta.unit} do
            {"gte", _} -> {meta.up, n}
            {"gt", :count} -> {meta.up, n + 1}
            {"gt", :level} -> {meta.up, n}
            # "fewer than N" reads lt; lte N is "fewer than N + 1" for counts.
            {"lt", :count} -> {meta.down, n}
            {"lte", :count} -> {down_lte(meta.down), n}
            {"lt", :level} -> {meta.down, n}
            {"lte", :level} -> {meta.down, n}
            {"eq", _} -> {meta.up, n}
          end

        template |> String.replace("%n", to_string(n)) |> singular(n)
    end
  end

  # What the row's "already true" line promises (stress set 5, Sep 30 2026):
  # an automation that changes the page, tells everyone or closes RSVPs is
  # not one that "tells you".
  defp what_happens(%{"edit" => e}) when is_binary(e), do: "the page changes"
  defp what_happens(%{"tell_everyone" => w}) when is_binary(w), do: "everyone is told"
  defp what_happens(%{"then" => t}) when is_binary(t), do: "it runs"
  defp what_happens(%{"change" => %{}}), do: "it runs"
  defp what_happens(_), do: "Mimi tells you"

  # A count rendered from the event's facts reads "1 people say maybe" when
  # the number is one; only a standalone 1 is made singular ("11 people" stays).
  defp one_count(text) do
    if Regex.match?(~r/(?<![\d.])1 (people|spots)\b/, text), do: singular(text, 1), else: text
  end

  # "When 1 people are going" → "When 1 person is going".
  defp singular(s, 1) do
    s
    |> String.replace("1 people are", "1 person is")
    |> String.replace("1 people have", "1 person has")
    |> String.replace("1 people say", "1 person says")
    |> String.replace("1 people still", "1 person still")
    |> String.replace("1 people need", "1 person needs")
    |> String.replace("1 spots are", "1 spot is")
    |> String.replace("1 spots open", "1 spot opens")
    |> String.replace("1 bring-list spots are", "1 bring-list spot is")
    |> String.replace("1 bring-list items are", "1 bring-list item is")
    |> String.replace("1 are coming", "1 is coming")
    |> String.replace("1 are joining", "1 is joining")
    |> String.replace("1 are going", "1 is going")
  end

  defp singular(s, _), do: s

  # A `lte` count reads naturally in the "only N" templates and needs the
  # number shifted in the "fewer than N" ones.
  defp down_lte(template) do
    if String.contains?(template, "fewer than %n"),
      do: String.replace(template, "fewer than %n", "%n or fewer"),
      else: template
  end

  defp trunc_num(v) when is_float(v) and v == trunc(v), do: trunc(v)
  defp trunc_num(v), do: v

  # An item is the host's own name for it – "A hand setting up", "Something
  # to drink" – so inside a sentence it is quoted rather than re-cased
  # (WALK-LOG journey 4: "When someone takes A hand setting up").
  # Lower-casing it would break "Sam's salsa".
  defp q(item), do: "“#{item}”"

  defp named_sentence(%{"list" => "answered_names", "value" => who}), do: "When #{who} answers"
  defp named_sentence(%{"list" => "going_names", "value" => who}), do: "When #{who} says they're going"
  defp named_sentence(%{"list" => "claimed_item_names", "value" => item}), do: "When someone takes #{q(item)}"
  defp named_sentence(%{"list" => "open_item_names", "value" => item}), do: "If #{q(item)} frees up again"
  defp named_sentence(%{"list" => "need_names", "value" => need}), do: "When anyone picks #{q(need)}"

  defp time_sentence(s, ctx) do
    phrase = quote_when(s, false) |> String.capitalize()
    if Map.get(ctx, :lifecycle) == "recurring", do: phrase <> ", each time", else: phrase
  end

  # "the night before", "2 hours before it starts", …
  defp quote_when(s, quoted? \\ true) do
    phrase =
      case s do
        %{"anchor" => "day", "offset_days" => d} = s -> day_phrase(d, at_hours(s["at"] || @default_morning))
        %{"anchor" => a, "offset_hours" => o} -> hour_phrase(a, o)
        _ -> "time"
      end

    if quoted?, do: "\"#{phrase}\"", else: phrase
  end

  defp day_phrase(-1, h) when h >= 17, do: "the night before"
  defp day_phrase(-1, h) when h < 12, do: "the morning before"
  defp day_phrase(-1, _), do: "the day before"
  defp day_phrase(0, h) when h < 12, do: "the morning of"
  defp day_phrase(0, _), do: "on the day"
  defp day_phrase(1, h) when h < 12, do: "the morning after"
  defp day_phrase(1, h) when h >= 17, do: "the evening after"
  defp day_phrase(1, _), do: "the day after"
  defp day_phrase(-7, _), do: "a week before"
  defp day_phrase(7, _), do: "a week after"
  defp day_phrase(d, _) when d < 0, do: "#{-d} days before"
  defp day_phrase(d, _), do: "#{d} days after"

  defp hour_phrase("start", o) when o == 0, do: "when it starts"
  defp hour_phrase("end", o) when o == 0, do: "when it ends"
  defp hour_phrase(a, o) when o < 0, do: "#{hours_word(-o)} before it #{verb(a)}"
  defp hour_phrase(a, o), do: "#{hours_word(o)} after it #{verb(a)}"

  defp verb("start"), do: "starts"
  defp verb(_), do: "ends"

  defp hours_word(h) when h < 1, do: "#{round(h * 60)} minutes"
  defp hours_word(h) when h == 1, do: "an hour"

  defp hours_word(h) do
    n = trunc_num(h * 1.0)
    "#{if is_float(n), do: :erlang.float_to_binary(n, decimals: 1), else: n} hours"
  end

  defp still_sentence(%{"condition" => c, "by" => by} = s, _ctx) do
    when_part =
      case by do
        %{"days_before" => 0} -> "on the day"
        %{"days_before" => 1} -> if at_hours(s["at"]) >= 17, do: "the night before", else: "the day before"
        %{"days_before" => n} -> "#{n} days before"
        %{"date" => iso} -> "by #{fmt_day(Autogenesis.Occurrence.date_of(iso))}"
      end

    case c do
      %{"kind" => "named", "list" => "open_item_names", "value" => item} ->
        "If #{q(item)} is still unclaimed #{String.replace_prefix(when_part, "by ", "on ")}"

      %{"kind" => "named", "list" => "claimed_item_names", "value" => item} ->
        "If someone has taken #{q(item)} #{when_part}"

      %{"kind" => "named", "list" => "answered_names", "value" => who} ->
        "If #{who} has answered #{when_part}"

      %{"kind" => "named", "list" => "going_names", "value" => who} ->
        "If #{who} is going #{when_part}"

      %{"kind" => "named", "list" => "need_names", "value" => need} ->
        "If anyone has picked #{q(need)} #{when_part}"

      %{"kind" => "count"} ->
        c |> count_sentence() |> String.replace(~r/^(When|If) /, "If ") |> Kernel.<>(" #{when_part}")
    end
  end

  # The push text, filled at fire time.
  defp body(%{"kind" => "count", "fact" => f} = s), do: count_body(f, s)
  defp body(%{"kind" => "named"} = s), do: named_body(s)
  defp body(%{"kind" => "still", "condition" => %{"kind" => "count", "fact" => f} = c} = s), do: s["note"] || count_body(f, c)
  defp body(%{"kind" => "still", "condition" => c} = s), do: s["note"] || named_body(c)
  defp body(%{"kind" => "time"} = s), do: s["note"] || "Here's your reminder – #{quote_when(s, false)}."

  # One list's count reads its own number, and says which list.
  defp count_body(f, %{"on" => src, "on_name" => name}) when is_binary(src) do
    @count_facts[f].body
    |> String.replace("${#{f}}", "${lists.#{src}.#{f}}")
    |> String.replace("bring-list ", "")
    |> Kernel.<>(" on #{q(name)}")
  end

  defp count_body(f, _), do: @count_facts[f].body

  defp named_body(%{"list" => "answered_names", "value" => who}), do: "#{who} answered"
  defp named_body(%{"list" => "going_names", "value" => who}), do: "#{who} is going"
  defp named_body(%{"list" => "claimed_item_names", "value" => item}), do: "Someone took #{q(item)}"
  defp named_body(%{"list" => "open_item_names", "value" => item}), do: "#{q(item)} is unclaimed"
  defp named_body(%{"list" => "need_names", "value" => need}), do: "Someone coming picked #{q(need)}"

  # The line under the sentence: the resolved date, or what is already true.
  defp detail(%{"kind" => "time"} = s, ctx, _matched) do
    case moment(s, ctx) do
      %NaiveDateTime{} = at ->
        prefix = if Map.get(ctx, :lifecycle) == "recurring", do: "Next: ", else: ""
        prefix <> fmt_moment(at)

      _ ->
        nil
    end
  end

  defp detail(%{"kind" => "count"} = s, ctx, true) do
    now = s |> body() |> Trigger.render_message(Map.get(ctx, :facts, %{}), "event") |> one_count()
    "#{now} now – #{what_happens(s)} the next time it happens."
  end

  # A named thing already true is said plainly: Sam answering is not a line
  # that comes round again the way a count does.
  defp detail(%{"kind" => "named", "list" => "answered_names", "value" => who}, _ctx, true), do: "#{who} has already answered."
  defp detail(%{"kind" => "named", "list" => "going_names", "value" => who}, _ctx, true), do: "#{who} is already going."
  defp detail(%{"kind" => "named", "list" => "claimed_item_names", "value" => item}, _ctx, true), do: "Someone has already taken #{q(item)}."
  defp detail(%{"kind" => "named", "list" => "open_item_names", "value" => item}, _ctx, true), do: "#{q(item)} is open right now."
  defp detail(%{"kind" => "named", "list" => "need_names", "value" => need}, _ctx, true), do: "Someone coming has already picked #{q(need)}."

  defp detail(s, _ctx, true), do: "That's already true – #{what_happens(s)} if it stops and comes back."

  defp detail(%{"kind" => "count", "fact" => f}, ctx, false) when f in ~w(rain_chance high_temp low_temp) do
    if is_nil(get_in(ctx, [:facts, f])), do: "No forecast yet – Mimi checks once there is one.", else: nil
  end

  defp detail(%{"kind" => "still", "by" => %{"days_before" => n}}, ctx, _) do
    case Map.get(ctx, :next_date) do
      %Date{} = d -> fmt_day(Date.add(d, -n))
      _ -> nil
    end
  end

  defp detail(_, _, _), do: nil

  # ── small things ────────────────────────────────────────────────────────────

  defp number_or_bool(v) when is_number(v) or is_boolean(v), do: v

  defp number_or_bool(v) when is_binary(v) do
    case String.downcase(String.trim(v)) do
      "true" -> true
      "false" -> false
      s ->
        case Float.parse(s) do
          {n, _} -> trunc_num(n)
          :error -> v
        end
    end
  end

  defp number_or_bool(v), do: v

  defp at_hours(at) do
    case clock(at || @default_morning) do
      %Time{hour: h, minute: m} -> h + m / 60
      _ -> 9
    end
  end

  defp clock(t) when is_binary(t) do
    with [_, h, m] <- Regex.run(~r/^\s*(\d{1,2}):(\d{2})/, t),
         {:ok, time} <- Time.new(String.to_integer(h), String.to_integer(m), 0) do
      time
    else
      _ -> nil
    end
  end

  defp clock(_), do: nil

  defp round2(n), do: trunc_num(Float.round(n * 1.0, 2))

  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)
  @days ~w(Mon Tue Wed Thu Fri Sat Sun)

  defp fmt_day(%Date{} = d),
    do: "#{Enum.at(@days, Date.day_of_week(d) - 1)} #{d.day} #{Enum.at(@months, d.month - 1)}"

  defp fmt_moment(%NaiveDateTime{} = at) do
    h = rem(at.hour, 12)
    h = if h == 0, do: 12, else: h
    mm = if at.minute == 0, do: "", else: ":" <> String.pad_leading(to_string(at.minute), 2, "0")
    "#{fmt_day(NaiveDateTime.to_date(at))}, #{h}#{mm} #{if at.hour >= 12, do: "PM", else: "AM"}"
  end
end
