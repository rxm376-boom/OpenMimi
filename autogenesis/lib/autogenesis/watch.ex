defmodule Autogenesis.Watch do
  @moduledoc """
  EVENT-ALERTS-PLAN §3.4 and §7 R8 — the preview and the commit behind a
  desk row's "Watch it".

  ## Preview holds, commit saves exactly what was held

  `preview/4` reads the host's sentence ONCE (`EventAlert.read/3`), checks and
  compiles it, and HOLDS the result server-side under a single-use token for
  thirty minutes. Nothing is saved. `commit/5` saves exactly the held attrs
  with no model call — so what the host read on the row is what runs, and a
  second reading can never come out differently from the first.

  ## One quota spend per request

  The model call is on the preview, so the `:automations` quota is charged
  there. A sentence that is not an event pattern (`kind: "none"`) is held too,
  and its commit runs the general `AutomationRouter.route/5` WITHOUT charging
  again. Before this, the fallback went through `add_automation`, which
  charged a second time for the same request.

  ## Where drafts live

  `Sandbox.Store` row `"watch_drafts"` per build — tiny, and it survives a
  deploy mid-tap. Expired drafts are dropped on every write.
  """

  require Logger

  alias Autogenesis.{EventAlert, EventFacts, Notifications, Sandbox}
  alias Autogenesis.Notifications.Rule

  @store_key "watch_drafts"
  @ttl_seconds 30 * 60

  @doc """
  Preview a sentence or a typed event condition for `user_id` on `build`. `opts`: `:rule_id` (a CHANGE to
  one of this host's event alerts), `:tool_call` (tests), `:now`.

  Returns `{:ok, reply}` with `"token"`, `"kind"`, `"sentence"`, `"detail"`,
  `"can_act"`, `"already"` — or `{:error, sentence}`.
  """
  def preview(build, user_id, sentence, opts \\ []) do
    result = read_sentence(build, user_id, sentence, opts)
    count_read(build, user_id, opts, result)
    result
  end

  # Human and agent clients submit the same bounded event condition.
  defp read_sentence(build, user_id, %{"kind" => kind} = rule, opts) when kind in ~w(count time named still) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with :ok <- Autogenesis.MCP.Input.validate(rule, Autogenesis.AgentAutomations.rule_schema()),
         {:ok, current} <- current_rule(build, user_id, opts[:rule_id]),
         {:ok, ctx} <- EventFacts.preview_context(build.id, user_id, now),
         {:ok, p} <- EventAlert.preview(rule, ctx) do
      preview_event(build, user_id, p.sentence, p, now, current, opts)
    end
  end

  defp read_sentence(_, _, input, _) when not is_binary(input),
    do: {:error, "Choose an event fact or a time to watch."}

  defp read_sentence(build, user_id, sentence, opts) do
    sentence = sentence |> to_string() |> String.trim() |> String.slice(0, 500)
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with :ok <- present(sentence),
         {:ok, current} <- current_rule(build, user_id, opts[:rule_id]),
         :ok <- Autogenesis.SpamGuard.check_generation_quota(:automations, user_id),
         {:ok, ctx} <- EventFacts.preview_context(build.id, user_id, now),
         ctx = Map.put(ctx, :ast, page_ast(build)),
         {:ok, shape} <- EventAlert.read(sentence, ctx, tool_call: opts[:tool_call], current: current_reading(current)) do
      case {countdown_words(build, shape, opts), EventAlert.preview(shape, ctx)} do
        {{:ok, reply}, {:ok, _}} ->
          {:ok, reply}

        {_, {:ok, p}} ->
          preview_event(build, user_id, sentence, p, now, current, opts)

        {_, :none} when current != nil ->
          {:error, "That would make it a different kind of alert. Delete this one and tell Mimi what to watch instead."}

        {_, :none} ->
          general_preview(build, user_id, sentence, now, opts)

        {_, {:error, msg}} ->
          {:error, msg}
      end
    end
  end

  defp preview_event(build, user_id, sentence, p, now, current, opts) do
    with {:ok, edit_plan} <- plan_edit(build, p.edit, opts) do
      token =
        hold(build.id, %{
          "user_id" => user_id,
          "kind" => p.kind,
          "sentence" => p.sentence,
          "prompt" => sentence,
          "said" => said(opts),
          "rule_id" => current && current.id,
          "replaces" => replaces(opts),
          "last_matched" => p.last_matched,
          "attrs" => p.attrs,
          "edit_plan" => edit_plan
        }, now)

      {:ok,
       %{
         "token" => token,
         "kind" => p.kind,
         "sentence" => p.sentence,
         "detail" => p.detail,
         "can_act" => p.can_act,
         "acts" => p.can_act,
         "warning" => acts_warning(build, p.rsvp_act),
         # READ BEFORE IT RUNS: the words everyone gets, verbatim, and
         # the change the page gets, as the edit lane will make it.
         "words" => p.words,
         "edit" => edit_line(edit_plan),
         "already" => p.matched_now and p.kind != "time"
       }}
    end
  end

  # THE COUNTDOWN ALREADY SAYS IT (owner, Oct 1 2026). "Remind everyone the
  # day before to bring their dish" made an alert that told everyone the day
  # before – while Mimi's countdown sends its own day-before message, so
  # guests got two that morning. Words for everyone at a moment the countdown
  # marks are that message's words: the row offers to change them instead,
  # the tap is the words sheet's own write. A time of its own ("at 6pm"), or
  # anything else the alert would do, keeps it an alert.
  @countdown %{-7 => "arc.d7", -1 => "arc.d1", 0 => "arc.d0", 1 => "arc.wrap"}

  defp countdown_words(_build, %{"kind" => "time", "tell_everyone" => words} = shape, opts)
       when is_binary(words) and words != "" do
    plain? = Enum.all?(~w(then change edit), &(shape[&1] in [nil, "", %{}, false]))

    with false <- opts[:rule_id] != nil or opts[:replaces] != nil,
         true <- plain?,
         line when is_binary(line) <- countdown_line(shape),
         %{label: label} <- Autogenesis.Words.entry(line),
         :ok <- Autogenesis.Words.valid_words(line, words) do
      moment = String.downcase(label)

      {:ok,
       %{
         "kind" => "countdown_words",
         "line" => line,
         "words" => words,
         "sentence" => "Change what Mimi says #{moment}",
         "detail" => "Guests already get a message #{moment} – these words go in its place, so they get one, not two.",
         "can_act" => false,
         "acts" => true,
         "already" => false
       }}
    else
      _ -> :no
    end
  rescue
    _ -> :no
  end

  defp countdown_words(_build, _shape, _opts), do: :no

  defp countdown_line(%{"anchor" => "day", "offset_days" => d} = s) when is_integer(d) do
    if s["at"] in [nil, "", "09:00"], do: Map.get(@countdown, d)
  end

  defp countdown_line(_), do: nil

  # NOT AN EVENT PATTERN: the general router, READ NOW rather than after the tap.
  #
  # This used to hold only the raw sentence and run the router on commit – a
  # model call after the tap that could build a scheduled message to everyone
  # whose words nobody had read (PRODUCT-FLOW "What we found"). Now the router
  # classifies and grounds here, the row shows what it will do and the exact
  # words guests would get, and commit saves the held spec with no model call.
  # Same quota spend as before: the one charge above covers this request.
  defp general_preview(build, user_id, sentence, now, opts) do
    tz = Keyword.get(opts, :tz_offset, 0)

    with {:ok, %{"spec" => spec} = read} <- Autogenesis.AutomationRouter.dry_run(build, user_id, sentence, tz, router_call: opts[:router_call]),
         :automation <- change_now(spec, sentence, opts),
         {:ok, edit_plan} <- plan_edit(build, spec["effect"] == "page_edit" && spec["edit"], opts) do
      words = read["words"]
      spec = if edit_plan, do: Map.put(spec, "edit_plan", edit_plan), else: spec

      token =
        hold(build.id, %{
          "user_id" => user_id,
          "kind" => "none",
          "prompt" => sentence,
          "said" => said(opts),
          "replaces" => replaces(opts),
          "spec" => spec,
          "words" => words
        }, now)

      {:ok,
       %{
         "token" => token,
         "kind" => "none",
         "sentence" => read["summary"],
         # The summary already quotes the words; this says who gets them.
         "detail" => if(is_binary(words), do: "Everyone on the event gets these exact words, signed Mimi"),
         "words" => words,
         "edit" => edit_line(edit_plan),
         "can_act" => false,
         # Anything but a note to the host is the event acting by itself.
         "acts" => spec["kind"] != "monitor" and spec["effect"] not in [nil, "notify"],
         "already" => false
       }}
    else
      {:now, _} = now ->
        now_reply(now)

      {:error, msg} when is_binary(msg) ->
        {:error, msg}

      _ ->
        {:error, "Mimi couldn't set that up. Try saying it another way."}
    end
  end

  # NO TRIGGER – a change to the event now, not something to watch. The row
  # comes back as the desk's own edit card, carrying the host's words, and
  # its one tap runs the same page edit Make it yours' Ask box runs (AskDoors:
  # one vocabulary, every box). Never a sentence sending the host elsewhere.
  # A request to CHANGE an existing automation into that is not one.
  defp change_now(%{"kind" => "now"}, sentence, opts) do
    if opts[:rule_id] || opts[:replaces],
      do: {:error, "That changes the event itself, not this automation."},
      else: {:now, said(opts) || sentence}
  end

  defp change_now(_spec, _sentence, _opts), do: :automation

  defp now_reply({:now, words}) do
    {:ok,
     %{
       "kind" => "edit_now",
       "sentence" => "Change the event",
       "detail" => "It goes on the event your guests see.",
       "edit" => words,
       "can_act" => false,
       "acts" => false,
       "already" => false
     }}
  end

  # A PAGE CHANGE IS WORKED OUT BEFORE THE TAP (AUTOMATIONS): the edit lane
  # runs now, against the page as it is, and the row says what it will
  # change. What is held is that plan, so the fire needs no model – and a
  # request the lanes cannot express is refused here, in words, not saved.
  # `opts[:edit_planner]` stands in for the lanes in tests.
  defp plan_edit(build, intent, opts) when is_binary(intent) do
    case Autogenesis.AutomationEdit.plan(build, intent, planner: opts[:edit_planner]) do
      {:ok, plan} -> {:ok, plan}
      {:error, msg} -> {:error, msg}
    end
  end

  defp plan_edit(_build, _intent, _opts), do: {:ok, nil}

  defp edit_line(%{"summary" => s}) when is_binary(s) and s != "", do: "Changes the page: " <> s
  defp edit_line(%{}), do: "Changes the page"
  defp edit_line(_), do: nil

  # The page's tree, for grounding a change to one of its values.
  defp page_ast(build) do
    case Jason.decode(build.raw_code || "") do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  # "Change it" on one of the host's automations (`auto:<kind>:<id>`): the new
  # reading replaces it, once the new one is saved.
  defp replaces(opts) do
    case opts[:replaces] do
      "auto:" <> _ = id -> id
      _ -> nil
    end
  end

  # What the host actually typed, when the desk sends it beside Mimi's reading
  # of it – kept as "You asked" (WALK-LOG journey 4: it quoted the model).
  defp said(opts) do
    case opts[:said] do
      s when is_binary(s) and s != "" -> s |> String.trim() |> String.slice(0, 500)
      _ -> nil
    end
  end

  # An alert that closes or reopens RSVPs does so only while the event's own
  # switch for that is on (Manager's `alerts` family, "Let it close or reopen
  # RSVPs" on every alert's page). The alert does not overrule that switch –
  # the host may have it off on purpose – but a host who asks for the act and
  # is not told it will not happen reads a silent no-op as a broken alert. So
  # the reading says so before the tap, and the alert still tells them.
  @doc false
  def acts_warning(build, true) do
    if Autogenesis.Manager.acts?(Autogenesis.Manager.settings_for(build), "alerts"),
      do: nil,
      else: acts_off_line()
  rescue
    _ -> nil
  end

  def acts_warning(_build, _can_act), do: nil

  @doc false
  def acts_off_line,
    do: "It won't close or reopen RSVPs while “Let it close or reopen RSVPs” is off – it will still tell you."

  defp present(""), do: {:error, "Tell Mimi what to watch."}
  defp present(_), do: :ok

  defp current_rule(_build, _user_id, nil), do: {:ok, nil}

  defp current_rule(build, user_id, rule_id) do
    case Autogenesis.Repo.get(Rule, rule_id) do
      %Rule{user_id: ^user_id, build_id: bid} = rule when bid == build.id ->
        if previewable?(rule), do: {:ok, rule}, else: {:error, "This alert can't be changed this way."}

      _ ->
        {:error, "That alert is gone."}
    end
  end

  defp current_reading(nil), do: nil
  defp current_reading(%Rule{shape: %{} = shape}) when map_size(shape) > 0, do: shape
  defp current_reading(%Rule{display_text: text, source_prompt: said}), do: text || said

  @doc """
  Can this rule be CHANGED through a preview? Any event alert, including one
  saved before shapes existed — as long as saving the new reading would not
  silently drop something it does. A preview's rule only ever closes or
  reopens RSVPs, so an older event rule that also changes the page keeps the
  old re-translation path rather than losing that effect.
  """
  def previewable?(%{topic: "event"} = rule) do
    case Map.get(rule, :shape) do
      %{} = shape when map_size(shape) > 0 ->
        true

      _ ->
        rule
        |> Map.get(:on_fire_actions)
        |> List.wrap()
        |> Enum.all?(&match?(%{"type" => "event_action"}, &1))
    end
  end

  def previewable?(_), do: false

  @doc """
  Commit a held preview. `channels` are the host's opt-ins ("email"); in-app
  is always added. `opts`: `:tz_offset` (the general route's clock), `:now`.

  Returns `{:ok, %{"rule_id", "sentence", "status"}}` or `{:error, sentence}`;
  `{:error, :expired}` tells the client to preview again.
  """
  def commit(build, user_id, token, channels, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    result =
      case take(build.id, token, user_id, now) do
        {:ok, %{"kind" => "none", "prompt" => prompt} = draft} ->
          {draft, route_general(build, user_id, prompt, draft, channels, opts)}

        {:ok, %{"rule_id" => rule_id} = draft} when is_integer(rule_id) ->
          {draft, change(build, user_id, rule_id, draft, channels)}

        {:ok, draft} ->
          {draft, create(build, user_id, draft, channels)}

        {:error, _} = err ->
          {nil, err}
      end

    case result do
      {%{} = draft, {:ok, _}} -> count_set_up(build, user_id, draft)
      _ -> :ok
    end

    case result do
      {%{"replaces" => "auto:" <> _ = old}, {:ok, _} = ok} ->
        retire(build, old)
        ok

      {_draft, res} ->
        res
    end
  end

  # ── the funnel (UX-AUDIT-12 M4: automations shipped with none) ─────────────
  #
  # `automation_read`: Mimi read a sentence back – its shape, what it would
  # do, new or a change, owner or co-host. `automation_refused`: she could
  # not – why, in a closed set. `automation_set_up`: the host tapped it. Fires
  # are counted in `AutomationLog`, page changes in `AutomationEdit`.

  defp count_read(build, user_id, opts, {:ok, reply}) do
    track("automation_read", build, user_id, %{
      "shape" => to_string(reply["kind"] || ""),
      "acts" => reply["acts"] == true,
      "tells_everyone" => is_binary(reply["words"]),
      "page_edit" => is_binary(reply["edit"]),
      "door" => door(opts)
    })
  end

  defp count_read(build, user_id, opts, {:error, msg}) do
    reason =
      cond do
        msg == EventAlert.too_complex() -> "too_complex"
        msg == Autogenesis.AutomationEdit.cant_plan() -> "cant_change_page"
        is_binary(msg) -> "unreadable"
        true -> "error"
      end

    track("automation_refused", build, user_id, %{"reason" => reason, "door" => door(opts)})
  end

  defp count_read(_build, _user_id, _opts, _), do: :ok

  defp count_set_up(build, user_id, draft) do
    {shape, does} = does(draft)

    track("automation_set_up", build, user_id, %{
      "shape" => shape,
      "does" => Enum.join(does, "+"),
      "door" => if(is_integer(draft["rule_id"]) or is_binary(draft["replaces"]), do: "change", else: "new")
    })
  end

  @doc false
  # What a held reading will do, as a short closed list: `{shape, [does]}`.
  def does(%{"kind" => "none", "spec" => %{} = spec}) do
    effect =
      case spec["effect"] do
        e when e in [nil, "notify"] -> "tell_host"
        "notify_all" -> "tell_everyone"
        "page_edit" -> "page_edit"
        _ -> "change"
      end

    {to_string(spec["kind"] || "none"), [effect]}
  end

  def does(%{} = draft) do
    extra =
      (get_in(draft, ["attrs", "on_fire_actions"]) || [])
      |> List.wrap()
      |> Enum.map(fn
        %{"type" => "event_action"} -> "rsvp"
        %{"type" => "page_edit"} -> "page_edit"
        %{"type" => t} when t in ["notify_all", "notify"] -> "tell_everyone"
        %{} -> "change"
        _ -> nil
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    {to_string(draft["kind"] || "alert"), ["tell_host" | extra]}
  end

  defp door(opts), do: if(opts[:rule_id] || opts[:replaces], do: "change", else: "new")

  defp track(event, build, user_id, props) do
    role = if Map.get(build, :owner_id) == user_id, do: "owner", else: "cohost"
    Autogenesis.Funnel.track(event, %{build_id: build.id, user_id: user_id, props: Map.put(props, "role", role)})
  end

  # "Change it" on a page automation: the new one is saved, so the old goes.
  defp retire(build, "auto:" <> rest) do
    case String.split(rest, ":", parts: 2) do
      [kind, id] -> Autogenesis.Automations.delete(build.id, kind, id)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  # The page edit the preview planned is filed now, on the tap, and the
  # placeholder the reading carried becomes the one action a fire runs.
  defp materialize(attrs, build, draft) do
    case draft["edit_plan"] do
      %{} = plan ->
        id = Autogenesis.AutomationEdit.save(build.id, plan, draft["sentence"])

        Map.update(attrs, "on_fire_actions", [], fn acts ->
          Enum.map(List.wrap(acts), fn
            %{"type" => "page_edit", "intent" => _} -> Autogenesis.AutomationEdit.action(id, plan)
            a -> a
          end)
        end)

      _ ->
        Map.update(attrs, "on_fire_actions", [], &Enum.reject(List.wrap(&1), fn a -> match?(%{"type" => "page_edit", "intent" => _}, a) end))
    end
  end

  defp create(build, user_id, draft, channels) do
    attrs =
      draft["attrs"]
      |> materialize(build, draft)
      |> Map.merge(%{
        "user_id" => user_id,
        "build_id" => build.id,
        # Injected here, never from the client or the model: `viewer_id` is
        # the gate EventFacts checks.
        "params" => %{"build_id" => build.id, "viewer_id" => user_id},
        "channels" => normalize_channels(channels),
        "source_prompt" => draft["said"] || draft["prompt"],
        "last_matched" => draft["last_matched"] == true
      })

    case Notifications.find_or_create_rule(attrs) do
      {:ok, rule, status} ->
        {:ok, %{"rule_id" => rule.id, "sentence" => rule.display_text || draft["sentence"], "status" => to_string(status)}}

      {:error, _} ->
        {:error, "Mimi couldn't save that alert. Try again."}
    end
  end

  # A CHANGE keeps the rule: same id, same history. The crossing is re-seeded
  # from the preview, because the old one described a different line.
  defp change(build, user_id, rule_id, draft, channels) do
    with %Rule{user_id: ^user_id, build_id: bid} = rule when bid == build.id <-
           Autogenesis.Repo.get(Rule, rule_id) do
      old_edits = for %{"type" => "page_edit", "edit_id" => e} <- List.wrap(rule.on_fire_actions), do: e

      attrs =
        draft["attrs"]
        |> materialize(build, draft)
        |> Map.take(~w(trigger_clauses trigger_combinator poll_interval_minutes display_text message_template on_fire_actions shape))
        |> Map.merge(%{
          "last_matched" => draft["last_matched"] == true,
          # The host's first words stay: the title already reads as the
          # change, and "You asked" quoting only "make it 3 hours before"
          # lost what the alert was (WALK-LOG journey 4).
          "source_prompt" => rule.source_prompt || draft["said"] || draft["prompt"],
          "channels" => if(channels == nil, do: rule.channels, else: normalize_channels(channels))
        })

      case rule |> Rule.changeset(attrs) |> Autogenesis.Repo.update() do
        {:ok, updated} ->
          # The change's own plan is filed; the one it replaced is not needed.
          Enum.each(old_edits, &Autogenesis.AutomationEdit.forget(build.id, &1))
          {:ok, %{"rule_id" => updated.id, "sentence" => updated.display_text, "status" => "changed"}}

        {:error, %Ecto.Changeset{errors: errors}} ->
          if Keyword.has_key?(errors, :dedup_key),
            do: {:error, "You already have an alert for exactly that."},
            else: {:error, "Mimi couldn't change that alert. Try again."}
      end
    else
      _ -> {:error, "That alert is gone."}
    end
  end

  # Saves the spec the preview held and showed. `words_read: true` is honest
  # only because it is: the row put the guests' words in front of the host
  # before this tap. A draft without a spec (held before the preview read the
  # router) is refused rather than read now, after the tap.
  defp route_general(build, user_id, prompt, draft, channels, opts) do
    tz = Keyword.get(opts, :tz_offset, 0)

    case draft do
      %{"spec" => %{} = spec} ->
        build
        |> Autogenesis.AutomationRouter.apply_spec(user_id, prompt, spec, tz,
          channels: normalize_channels(channels),
          words_read: true
        )
        |> general_result()

      _ ->
        {:error, :expired}
    end
  end

  defp general_result(result) do
    case result do
      {:ok, result} ->
        {:ok,
         %{
           "rule_id" => result["rule_id"],
           "sentence" => result["summary"],
           "status" => result["status"] || "created",
           "kind" => result["kind"]
         }}

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      _ ->
        {:error, "Mimi couldn't set that up. Try saying it another way."}
    end
  end

  defp normalize_channels(list) when is_list(list),
    do: Enum.uniq(["in_app" | Enum.filter(list, &(&1 in ["email", "push"]))])

  defp normalize_channels(_), do: ["in_app"]

  # ── the drafts ──────────────────────────────────────────────────────────────

  @doc false
  def hold(build_id, draft, now \\ DateTime.utc_now()) do
    token = 18 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    expires = now |> DateTime.add(@ttl_seconds, :second) |> DateTime.to_iso8601()

    drafts =
      build_id
      |> drafts()
      |> live(now)
      |> Map.put(token, Map.put(draft, "expires_at", expires))

    Sandbox.Store.put(build_id, @store_key, %{"drafts" => drafts})
    token
  end

  # Single use: taken whatever happens next, so a retry previews again rather
  # than committing twice.
  @doc false
  def take(build_id, token, user_id, now \\ DateTime.utc_now())

  def take(build_id, token, user_id, now) when is_binary(token) do
    all = drafts(build_id)
    draft = Map.get(all, token)
    Sandbox.Store.put(build_id, @store_key, %{"drafts" => all |> Map.delete(token) |> live(now)})

    cond do
      draft == nil -> {:error, :expired}
      draft["user_id"] != user_id -> {:error, "That preview isn't yours."}
      expired?(draft, now) -> {:error, :expired}
      true -> {:ok, draft}
    end
  end

  def take(_, _, _, _), do: {:error, :expired}

  defp drafts(build_id) do
    case Sandbox.Store.get_raw(build_id, @store_key, %{}) do
      %{"drafts" => %{} = d} -> d
      _ -> %{}
    end
  end

  defp live(drafts, now), do: drafts |> Enum.reject(fn {_, d} -> expired?(d, now) end) |> Map.new()

  defp expired?(%{"expires_at" => iso}, now) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _} -> DateTime.compare(at, now) != :gt
      _ -> true
    end
  end

  defp expired?(_, _), do: true
end
