defmodule Autogenesis.AutomationRouter do
  @moduledoc """
  Single natural-language entry point for "make my app do something for me".

  The user types one request ("remind me to take my meds at 8am", "tell me when
  someone logs a dose", "every Monday archive done items"). We classify the
  INTENT and route it:

    * monitor   → a per-user notification Rule that WATCHES data/activity
                  (delegated to `Notifications.translate_prompt_to_rule`).
    * scheduled → an in-app `scheduled_action` (cadence or time-of-day).
    * reminder  → an in-app date-based `due` trigger.

  DESIGN BOUNDARY (important): the flash model does ONLY non-AST work — it
  classifies and extracts plain params (time, message, which collection/date
  field). It NEVER authors or sees an AST. The scheduled/reminder nodes are built
  and inserted by DETERMINISTIC Elixir here, validated, and only then persisted —
  no evolve, no regeneration. Worst case is "nothing created + a clear message",
  never a silently broken automation.
  """

  require Logger

  alias Autogenesis.{Builds, Notifications, Sandbox}

  @min_minutes 15
  @max_minutes 10_080

  @doc """
  Route a free-text request. `tz_offset` (minutes) is the caller's device offset,
  used only when a scheduled automation specifies a clock time.

  Returns:
    {:ok, %{"kind" => kind, "summary" => text, ...}} | {:error, message}
  """
  def route(build, user_id, prompt, tz_offset \\ 0, opts \\ [])
      when is_binary(prompt) and is_list(opts) do
    case classify(build, prompt, opts) do
      {:ok, spec} -> apply_spec(build, user_id, prompt, spec, tz_offset, opts)
      {:error, reason} -> {:error, reason}
    end
  rescue
    e ->
      # True catch-all: no input can ever surface a raw error or crash the
      # channel. Unexpected failures become one clean, human message.
      Logger.error("AutomationRouter.route crashed: #{Exception.message(e)}")
      {:error, "Something went wrong setting that up. Try rephrasing it."}
  end

  @doc """
  READ BEFORE IT RUNS (PRODUCT-FLOW "What we found": a model-written message
  could reach guests unread). Classify `prompt` – the one model call – and
  ground it against the page WITHOUT saving anything.

  Returns `{:ok, %{"spec", "kind", "summary", "words"}}`: `spec` is what
  `apply_spec/6` saves later with no second model call, and `words` is the
  sentence guests would get (a `notify_all` effect's message), else nil. The
  caller shows `words` to the host before the tap; that is what makes
  `words_read: true` honest when it commits.
  """
  def dry_run(build, user_id, prompt, tz_offset \\ 0, opts \\ []) when is_binary(prompt) do
    with {:ok, spec} <- classify(build, prompt, opts),
         {:ok, result} <-
           apply_spec(build, user_id, prompt, spec, tz_offset, Keyword.merge(opts, dry_run: true, words_read: true)) do
      {:ok, Map.merge(result, %{"spec" => spec, "words" => guest_words(build, spec)})}
    end
  rescue
    e ->
      Logger.error("AutomationRouter.dry_run crashed: #{Exception.message(e)}")
      {:error, "Something went wrong reading that. Try rephrasing it."}
  end

  # The sentence a spec would put in front of guests, or nil.
  defp guest_words(build, %{"effect" => "notify_all"} = spec) do
    with {:ok, ast} <- decode_ast(build),
         {:ok, %{"message" => m, "type" => "notify_all"}} <- build_effect(ast, spec) do
      m
    else
      _ -> nil
    end
  end

  defp guest_words(_build, _spec), do: nil

  @doc """
  Save a classified `spec` – deterministic, no model call. `route/5` is
  `classify` then this; `Watch.commit/5` calls it with the spec its preview held.

  GUEST-FACING WORDS NEED A READER. A `notify_all` effect is saved only with
  `words_read: true`, which only a caller that showed the host the sentence
  first may pass (the Watch preview). Everyone else – the direct
  `add_automation` door, the desk's offline fallback – is told to go where the
  words can be read. `dry_run: true` grounds and validates but saves nothing.
  """
  def apply_spec(build, user_id, prompt, spec, tz_offset \\ 0, opts \\ [])

  def apply_spec(build, user_id, prompt, spec, tz_offset, opts) when is_map(spec) and is_list(opts) do
    cond do
      # A trigger that needs judging on every fire is refused before anything
      # is grounded, whatever kind the model paired with the flag.
      spec["needs_judgment"] == true ->
        {:error, Autogenesis.EventAlert.too_complex()}

      spec["effect"] == "notify_all" and spec["kind"] != "monitor" and
          Keyword.get(opts, :words_read) != true ->
        {:error, "To message everyone, ask Mimi on the desk – you'll read the words before anything is set up."}

      # A PAGE CHANGE NEEDS ITS PLAN, and the plan is made where the host can
      # see it (the desk's reading, `Watch.preview/4`). A dry run is that
      # reading's own first step, so it passes; a save must carry the plan.
      spec["effect"] == "page_edit" and Keyword.get(opts, :dry_run) != true and not is_map(spec["edit_plan"]) ->
        {:error, "To change the page, ask Mimi on the desk – you'll see the change before anything is set up."}

      true ->
        spec = file_edit_plan(build, spec, opts, prompt)
        dispatch(build, user_id, prompt, spec, tz_offset, Keyword.put(opts, :asked, prompt))
    end
  end

  def apply_spec(_build, _user_id, _prompt, _spec, _tz, _opts),
    do: {:error, "Mimi couldn't set that up. Try saying it another way."}

  # On the save (not the dry run), the plan the reading showed is filed and the
  # effect names it by id.
  defp file_edit_plan(build, %{"effect" => "page_edit", "edit_plan" => %{} = plan} = spec, opts, prompt) do
    if Keyword.get(opts, :dry_run) == true do
      spec
    else
      id = Autogenesis.AutomationEdit.save(build.id, plan, prompt)
      Map.put(spec, "edit_id", id)
    end
  end

  defp file_edit_plan(_build, spec, _opts, _prompt), do: spec

  defp dispatch(build, user_id, prompt, spec, tz_offset, opts) do
    dry? = Keyword.get(opts, :dry_run) == true

    case spec do
      # A REFUSAL THE READER ALREADY DECIDED wins over the kind it had to fill
      # in (the schema requires one). Checked after the kinds, "once" + an
      # error told a host asking for a plain page change "Tell me how long
      # from now", and a monitor that needs the page changed previewed as
      # "Mimi keeps an eye on this" (automation test, Sep 30 2026).
      %{"needs_app_change" => true} ->
        {:error, Notifications.evolve_app_msg()}

      %{"error" => err} when is_binary(err) and err != "" ->
        {:error, err}

      # NO TRIGGER: a change to the event now, not an automation. The reader
      # names it and the caller hands the host's words to the page-edit door
      # every Ask box shares (`Watch` answers with the desk's edit card) –
      # never a sentence sending the host somewhere else.
      %{"kind" => "now"} ->
        {:ok, %{"kind" => "now", "status" => "not_saved", "summary" => "Change the event now", "edit" => String.slice(prompt, 0, 300)}}

      # A monitor is its own translation – a per-user rule that tells the HOST,
      # never guests – so a dry run only names it; the rule is read on save.
      # The row names what reaches the host – the router's own words for it,
      # else theirs – never "Mimi keeps an eye on this", which said nothing
      # about what (stress pass, Sep 30 2026).
      %{"kind" => "monitor"} when dry? ->
        {:ok, %{"kind" => "monitor", "status" => "preview", "summary" => monitor_line(spec["message"], prompt)}}

      %{"kind" => "monitor"} ->
        route_monitor(build, user_id, prompt, opts)

      %{"kind" => "scheduled"} ->
        guard_owner(build, user_id, fn -> add_scheduled(build, spec, tz_offset, opts) end)

      %{"kind" => "reminder"} ->
        guard_owner(build, user_id, fn -> add_reminder(build, spec, opts) end)

      %{"kind" => "condition"} ->
        guard_owner(build, user_id, fn -> add_condition(build, spec, opts) end)

      %{"kind" => "becomes"} ->
        guard_owner(build, user_id, fn -> add_becomes(build, spec, opts) end)

      %{"kind" => "on_change"} ->
        guard_owner(build, user_id, fn -> add_on_change(build, spec, opts) end)

      %{"kind" => "once"} ->
        guard_owner(build, user_id, fn -> add_once(build, spec, opts) end)

      _other ->
        {:error,
         "I couldn't tell what you wanted to automate. Try: \"remind me at 8am to…\", \"tell me when someone adds…\", or \"every Monday…\"."}
    end
  end

  # Only the owner can change the shared app definition (scheduled/reminder live
  # in the AST). Monitors are per-user and handled separately.
  # UX-AUDIT-12 (owner, Sep 26 2026): an automation that changes the page is
  # every host's, like the page itself. (Named for when it was the owner's.)
  defp guard_owner(build, user_id, fun) do
    if Autogenesis.Sandbox.host?(build, user_id) do
      fun.()
    else
      {:error, "Only the host can add scheduled actions or reminders."}
    end
  end

  # ---- MONITOR (delegate to the existing, now-grounded translator) ---------

  defp monitor_line(message, prompt) do
    case String.trim(to_string(message || "")) do
      "" -> "Tells you when this happens: “#{prompt |> String.trim() |> String.slice(0, 120)}”"
      m -> "Tells you “#{String.slice(m, 0, 120)}” when it happens"
    end
  end

  defp route_monitor(build, user_id, prompt, opts) do
    case Notifications.translate_prompt_to_rule(build, user_id, prompt, opts) do
      {:ok, rule, status} ->
        {:ok,
         %{
           "kind" => "monitor",
           "status" => to_string(status),
           "rule_id" => rule.id,
           "summary" => rule.display_text || "Alert when conditions are met"
         }}

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, _other} ->
        {:error, "Could not create that alert."}
    end
  end

  # ---- SCHEDULED (deterministic AST insert) --------------------------------

  defp add_scheduled(build, spec, tz_offset, opts) do
    with {:ok, ast} <- decode_ast(build),
         {:ok, action} <- build_effect(ast, spec, opts),
         {:ok, time_fields} <- resolve_schedule(spec, tz_offset) do
      n = unique_suffix(ast)
      action_id = "auto_act_#{n}"
      sched_id = "auto_sched_#{n}"

      entry =
        %{
          "id" => sched_id,
          "action_id" => action_id,
          "every_minutes" => 1440,
          "created_at" => DateTime.utc_now() |> DateTime.to_iso8601()
        }
        |> Map.merge(time_fields)
        |> by_host(opts)

      new_ast =
        ast
        |> put_in_actions(action_id, action)
        |> update_in_list("scheduled_actions", &(&1 ++ [entry]))

      persist(build, new_ast, dry_run: Keyword.get(opts, :dry_run) == true,
        kind: "scheduled",
        summary: schedule_summary(effect_label(action), time_fields)
      )
    end
  end

  # ---- REMINDER (deterministic AST insert of a `due` trigger) --------------

  defp add_reminder(build, spec, opts) do
    with {:ok, ast} <- decode_ast(build),
         {:ok, collection} <- resolve_collection(ast, spec["collection"]),
         field when is_binary(field) and field != "" <- spec["date_field"] || :no_field,
         {:ok, action} <- build_effect(ast, spec, opts) do
      lead = clamp(to_int(spec["lead_minutes"], 1440))

      trigger =
        %{
          "due" => %{"collection" => collection, "field" => field, "within_minutes" => lead},
          "do" => [to_host(action)],
          "created_at" => DateTime.utc_now() |> DateTime.to_iso8601()
        }
        |> by_host(opts)

      new_ast = update_in_list(ast, "triggers", &(&1 ++ [trigger]))

      persist(build, new_ast, dry_run: Keyword.get(opts, :dry_run) == true,
        kind: "reminder",
        summary: "Near each #{humanize(field)} in #{humanize(collection)}: #{effect_label(action)}"
      )
    else
      :no_field ->
        {:error,
         "I couldn't tell which date to remind on. Tell me the field, e.g. \"remind me before refill_date\"."}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ---- CONDITION (deterministic `when` threshold trigger) -------------------

  defp add_condition(build, spec, opts) do
    with {:ok, ast} <- decode_ast(build),
         {:ok, expr, cond_label} <- build_condition(ast, spec),
         {:ok, action} <- build_effect(ast, spec, opts) do
      trigger =
        %{
          "when" => expr,
          "do" => [to_host(action)],
          "created_at" => DateTime.utc_now() |> DateTime.to_iso8601()
        }
        |> by_host(opts)

      new_ast = update_in_list(ast, "triggers", &(&1 ++ [trigger]))

      persist(build, new_ast, dry_run: Keyword.get(opts, :dry_run) == true,
        kind: "condition",
        summary: "When #{cond_label}: #{effect_label(action)}"
      )
    end
  end

  # ---- BECOMES (per-RECORD field transition — "when a task is marked done") --
  # Fires once per row when its `field` transitions TO `becomes_value`, with that
  # record as $action_payload. The runtime twin of the build-time `becomes`
  # trigger — what "condition" (a global value threshold) can't express per-row.
  defp add_becomes(build, spec, opts) do
    with {:ok, ast} <- decode_ast(build),
         {:ok, collection} <- resolve_collection(ast, spec["collection"]),
         field when is_binary(field) and field != "" <- spec["becomes_field"] || :no_field,
         true <- (spec["becomes_value"] not in [nil, ""]) || :no_value,
         {:ok, action} <- build_effect(ast, spec, opts) do
      target = spec["becomes_value"]

      trigger =
        %{
          "collection" => collection,
          "field" => field,
          "becomes" => target,
          "do" => [to_host(action)],
          "created_at" => DateTime.utc_now() |> DateTime.to_iso8601()
        }
        |> by_host(opts)

      new_ast = update_in_list(ast, "triggers", &(&1 ++ [trigger]))

      persist(build, new_ast, dry_run: Keyword.get(opts, :dry_run) == true,
        kind: "becomes",
        summary: "When a #{humanize(field)} in #{humanize(collection)} becomes “#{strip_q(literal_of(target))}”: #{effect_label(action)}"
      )
    else
      :no_field ->
        {:error,
         "I couldn't tell which field to watch. Try \"when a task's status becomes done…\"."}

      :no_value ->
        {:error, "Tell me what it should change to, e.g. \"when status becomes done\"."}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ---- ON_CHANGE (a stored value CHANGED at all — "whenever the total updates")
  defp add_on_change(build, spec, opts) do
    with {:ok, ast} <- decode_ast(build),
         {:ok, action} <- build_effect(ast, spec, opts) do
      field = to_string(spec["change_field"] || spec["condition_field"] || "")
      keys = state_and_derived_keys(ast)

      case resolve_key(field, keys) do
        {:ok, key} ->
          trigger =
            %{
              "on_change" => "$state.#{key}",
              "do" => [to_host(action)],
              "created_at" => DateTime.utc_now() |> DateTime.to_iso8601()
            }
            |> by_host(opts)

          new_ast = update_in_list(ast, "triggers", &(&1 ++ [trigger]))

          persist(build, new_ast, dry_run: Keyword.get(opts, :dry_run) == true,
            kind: "on_change",
            summary: "When anything in #{humanize(key)} changes: #{effect_label(action)}"
          )

        {:error, _} ->
          {:error,
           "I couldn't find a value to watch for changes. This app tracks: #{humanize_list(keys)}."}
      end
    end
  end

  # A best-effort printable of a becomes target (string/number/bool).
  defp literal_of(v) when is_binary(v), do: v
  defp literal_of(v), do: inspect(v)

  # ---- ONCE (one-shot deferred action — "remind me in 2 hours") -------------
  # No AST change: registers a deferred entry the ScheduleRunner fires once then
  # drops. Delay is relative minutes from now (capped at 1 week).
  defp add_once(build, spec, opts) do
    with {:ok, ast} <- decode_ast(build),
         {:ok, action} <- build_effect(ast, spec, opts) do
      mins = to_int(spec["delay_minutes"], 0)

      if mins <= 0 do
        {:error, "Tell me how long from now, e.g. \"remind me in 2 hours\"."}
      else
        # One-shots can be far out ("in 2 weeks"); cap generously at ~1 year.
        mins = min(mins, 525_600)
        fire_at = DateTime.utc_now() |> DateTime.add(mins * 60, :second) |> DateTime.to_iso8601()

        # Carry the delay (+ channels) into the action's delivery data so a FIRED
        # one-off in History can be re-armed ("refresh") even though the deferred
        # entry is dropped after firing. delay_minutes also lives on the entry
        # for the still-pending case.
        action = put_reminder_meta(action, mins)

        entry =
          %{
            "id" => Ecto.UUID.generate(),
            "fire_at" => fire_at,
            "delay_minutes" => mins,
            "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
            "do" => [action]
          }
          |> by_host(opts)

        # A dry run (the Watch preview) saves nothing; the delay counts from
        # the tap that saves it, not from the reading.
        unless Keyword.get(opts, :dry_run) == true do
          existing =
            case Autogenesis.Sandbox.Store.get_raw(build.id, "deferred", %{"entries" => []}) do
              %{"entries" => l} when is_list(l) -> l
              _ -> []
            end

          Autogenesis.Sandbox.Store.put(build.id, "deferred", %{"entries" => existing ++ [entry]})
        end

        {:ok,
         %{
           "kind" => "once",
           "status" => if(Keyword.get(opts, :dry_run) == true, do: "preview", else: "created"),
           "summary" => "#{effect_label(action)} – in #{humanize_minutes(mins)}"
         }}
      end
    end
  end

  # Build a `when` expression string grounded in a real state/derived key.
  # Returns {:ok, "$state.<key> >= <n>", "points ≥ 50"} | {:error, msg}.
  defp build_condition(ast, spec) do
    field = to_string(spec["condition_field"] || "")
    op = spec["condition_op"] || "gte"
    raw = spec["condition_value"]

    keys = state_and_derived_keys(ast)

    with {:ok, key} <- resolve_key(field, keys),
         {:ok, sym} <- op_symbol(op),
         {:ok, val} <- literal(raw) do
      {:ok, "$state.#{key} #{sym} #{val}", "#{key} #{sym} #{strip_q(val)}"}
    else
      {:error, :no_key} ->
        {:error,
         "I couldn't find something to watch for that. This app tracks: #{humanize_list(keys)}."}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ---- EFFECT (what the automation DOES) -----------------------------------
  #
  # Tiers, in order of how the request maps to the app's real vocabulary:
  #   notify    → just tell the user (works everywhere).
  #   increment/decrement → a numeric state key (+N / -N).
  #   run_action → inline a COPY of an existing app action (e.g. redeem_reward),
  #                refused if it depends on $action_payload (needs a manual pick).
  # Anything that can't be grounded returns a friendly {:error, _} — never a
  # broken node, and never an evolve.
  #
  # PUBLIC: the Notifications translators ground rule `on_fire_actions` with
  # this SAME effect vocabulary + key/action resolution, so "when bitcoin
  # drops, set my mood to sad" resolves (and errors) exactly like "every
  # Monday, clear the list" does. One grounding, every entry point.
  def build_effect(ast, spec, opts \\ []) do
    channels = notify_channels(opts)

    case spec["effect"] do
      # AUTOMATIONS: a change to what the page shows. Before the plan is filed
      # it is the host's intent (the reading's dry run); after, the id of the
      # plan `Autogenesis.AutomationEdit` keeps. Never a tree fragment.
      "page_edit" ->
        case spec do
          %{"edit_id" => id, "edit_plan" => %{} = plan} when is_binary(id) ->
            {:ok, Autogenesis.AutomationEdit.action(id, plan)}

          %{"edit" => intent} when is_binary(intent) and intent != "" ->
            {:ok, %{"type" => "page_edit", "intent" => String.slice(String.trim(intent), 0, 300)}}

          _ ->
            {:error, "Tell Mimi what should change on the page."}
        end

      "increment" -> build_delta(ast, spec, "increment_number")
      "decrement" -> build_delta(ast, spec, "decrement_number")
      "run_action" -> build_run_action(ast, spec)
      "event_action" -> build_event_action(spec)
      "set_value" -> build_set_value(ast, spec)
      "toggle" -> build_toggle(ast, spec)
      "clear" -> build_clear(ast, spec)
      "remove_matching" -> build_remove_matching(ast, spec)
      "notify_all" ->
        {:ok,
         maybe_put_channels(
           %{
             "type" => "notify_all",
             "message" => clean_message(spec["message"]) || "Update",
             # ATTRIBUTION — HER RULE: if Mimi sent it, it carries Mimi's
             # signature, whether a host tapped a suggested action or it ran
             # by itself. An automation is the second of those: the host said
             # what they wanted watched and the MODEL wrote the sentence that
             # goes out. The host now reads it on the Watch row before it is
             # saved (apply_spec's `words_read`), but it is still the model's
             # sentence. So the words are Mimi's, and a guest is told.
             #
             # This was the one caller of seven left undeclared when
             # Attribution shipped, because the host DID author the
             # instruction and it was not obvious whose the sentence was.
             # It is settled now, and the failure directions decide it either
             # way: an untagged Mimi sentence puts the host back in the
             # nagger's chair, which is the thing the manager exists to
             # prevent.
             "written_by" => "mimi"
           },
           channels
         )}

      _ ->
        {:ok,
         maybe_put_channels(
           # NOT TAGGED, and the asymmetry is the point rather than an
           # omission: `notify` reaches ONE person — the caller, the owner, or
           # a named id — and is nearly always the automation's own setter
           # telling themselves something. The signature exists so a GUEST
           # knows whose words reached them; on a message to yourself it is
           # noise. This branch also grounds the personal alert rules
           # ("when bitcoin drops, tell me"), which are somebody subscribing
           # to their own event and never an audience.
           %{"type" => "notify", "message" => clean_message(spec["message"]) || "Reminder"},
           channels
         )}
    end
  end

  # EVENT ACTION — the one effect here that is not a change to the PAGE.
  #
  # Everything else in this vocabulary writes state or runs an action declared
  # in the tree, and is grounded against that tree. This one reaches a
  # PLATFORM-owned door instead — close RSVPs, reopen them, let the next person
  # in — so there is nothing in the AST to ground it against, and it is
  # validated against the Manager's small allow-list instead.
  #
  # The allow-list is the whole safety argument: a threshold a host typed once
  # may open a door, and may never speak to their guests.
  defp build_event_action(spec) do
    # The translators name it `target`, like every other effect's subject; a
    # direct caller may name it `verb`. Read both rather than making one of
    # them a silent no-op.
    verb = (spec["target"] || spec["verb"]) |> to_string() |> String.trim()

    if Autogenesis.Manager.alert_verb?(verb) do
      {:ok, %{"type" => "event_action", "verb" => verb}}
    else
      {:error, "An alert can't do \"#{verb}\" to an event."}
    end
  end

  # The delivery channels the user chose (email/push beyond the always-on
  # in-app). Stamped onto the notify/notify_all action so the sweeper that later
  # fires this reminder/scheduled action delivers on those channels. Returns nil
  # when only in-app, keeping the AST clean for plain in-app notifies.
  defp notify_channels(opts) do
    case Keyword.get(opts, :channels) do
      list when is_list(list) ->
        extra =
          list
          |> Enum.map(&to_string/1)
          |> Enum.filter(&(&1 in ["email", "push"]))

        case extra do
          [] -> nil
          _ -> Enum.uniq(["in_app" | extra])
        end

      _ ->
        nil
    end
  end

  defp maybe_put_channels(action, nil), do: action
  defp maybe_put_channels(action, channels), do: Map.put(action, "channels", channels)

  # Stamp the original delay (+ chosen channels) into a notify/notify_all
  # action's delivery `data`, so a FIRED one-off in History carries enough to be
  # re-armed. Non-notify effects are left untouched.
  defp put_reminder_meta(%{"type" => t} = action, mins)
       when t in ["notify", "notify_all"] do
    meta = %{"delay_minutes" => mins}

    meta =
      case Map.get(action, "channels") do
        ch when is_list(ch) -> Map.put(meta, "channels", ch)
        _ -> meta
      end

    Map.update(action, "data", meta, fn d -> Map.merge(d || %{}, meta) end)
  end

  defp put_reminder_meta(action, _mins), do: action

  defp build_set_value(ast, spec) do
    case resolve_key(to_string(spec["target"] || ""), state_keys(ast)) do
      {:ok, key} ->
        {:ok, %{"type" => "update_state", "target" => key, "value_source" => spec["value"]}}

      {:error, :no_key} ->
        {:error, "I couldn't find a value to set. This app tracks: #{humanize_list(state_keys(ast))}."}
    end
  end

  defp build_toggle(ast, spec) do
    case resolve_key(to_string(spec["target"] || ""), state_keys(ast)) do
      {:ok, key} ->
        {:ok, %{"type" => "toggle_boolean", "target" => key}}

      {:error, :no_key} ->
        {:error, "I couldn't find a switch to flip. This app tracks: #{humanize_list(state_keys(ast))}."}
    end
  end

  # Clear EVERYTHING from a target. A durable collection → collection_clear; a
  # $state list → array_clear ([]); a $state scalar → clear_state (nil).
  defp build_clear(ast, spec) do
    target = to_string(spec["target"] || spec["collection"] || "")
    colls = known_collections(ast)
    skeys = state_keys(ast)

    cond do
      match?({:ok, _}, resolve_key(target, colls)) ->
        {:ok, coll} = resolve_key(target, colls)
        {:ok, %{"type" => "collection_clear", "collection" => coll}}

      match?({:ok, _}, resolve_key(target, skeys)) ->
        {:ok, key} = resolve_key(target, skeys)
        type = if is_list(get_in(ast, ["state", key])), do: "array_clear", else: "clear_state"
        {:ok, %{"type" => type, "target" => key}}

      true ->
        {:error, "I couldn't find what to clear. This app has: #{humanize_list(colls ++ skeys)}."}
    end
  end

  # Remove the rows in a collection that match a field = value.
  defp build_remove_matching(ast, spec) do
    with {:ok, coll} <- resolve_collection(ast, spec["collection"] || spec["target"]),
         field when is_binary(field) and field != "" <- spec["match_field"] || :no_field do
      {:ok,
       %{
         "type" => "collection_delete",
         "collection" => coll,
         "match_key" => field,
         "match_value" => spec["match_value"]
       }}
    else
      :no_field ->
        {:error,
         "Tell me which field decides what to remove, e.g. \"remove items where status is done\"."}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp build_delta(ast, spec, type) do
    keys = state_keys(ast)

    case resolve_key(to_string(spec["target"] || ""), keys) do
      {:ok, key} ->
        {:ok, %{"type" => type, "target" => key, "amount" => to_int(spec["amount"], 1)}}

      {:error, :no_key} ->
        {:error,
         "I couldn't find a number to change. This app tracks: #{humanize_list(keys)}."}
    end
  end

  defp build_run_action(ast, spec) do
    actions = Map.get(ast, "actions", %{})
    ref = to_string(spec["action_ref"] || spec["message"] || "")
    ids = Map.keys(actions)
    # Fixed arguments to run the action with (scalar or object). Lets a
    # parameterized action ("redeem the coffee reward") run on its own — its
    # $action_payload / $action_payload.field resolve against these.
    args = spec["action_args"]

    case resolve_key(ref, ids) do
      {:ok, id} ->
        def = Map.get(actions, id)

        cond do
          not is_map(def) ->
            {:error, "That action can't be run automatically."}

          payload_dependent?(def) and is_nil(args) ->
            {:error,
             "\"#{humanize(id)}\" needs a value each time — tell me which one (e.g. add \"…the coffee reward\")."}

          true ->
            # Inline a COPY of the action. If fixed args were given, set them as
            # the action's payload (survives execution thanks to put_new threading).
            node = Map.put(def, "__auto_label__", id)
            {:ok, if(is_nil(args), do: node, else: Map.put(node, "payload", args))}
        end

      {:error, :no_key} ->
        {:error, "I couldn't find a matching thing this app can do. It can: #{humanize_list(ids)}."}
    end
  end

  # Refuse to auto-run actions that read $action_payload — there's no payload in
  # a scheduled/triggered context, so they'd misfire.
  defp payload_dependent?(def) do
    def |> Jason.encode!() |> String.contains?("$action_payload")
  rescue
    _ -> false
  end

  # WHO MADE IT (AUTOMATIONS): everything this router writes, it writes because
  # the host asked – so it is stamped, and the desk lists it with the host's
  # own alerts ("what you set up") rather than with what the page was built
  # with. `asked` is their sentence, for "You asked" on its page.
  defp by_host(map, opts) do
    case Keyword.get(opts, :asked) do
      s when is_binary(s) and s != "" -> Map.merge(map, %{"by" => "host", "asked" => String.slice(String.trim(s), 0, 500)})
      _ -> Map.put(map, "by", "host")
    end
  end

  # "TELL ME" MEANS THE HOST. A trigger fires as whoever moved the data – often
  # a guest – and an unaddressed notify goes to the one who acted, so "tell me
  # when the tally hits 50" told the guest whose tap reached 50. Only the owner
  # can set these up here (guard_owner), so "me" is the owner.
  defp to_host(%{"type" => "notify"} = action), do: Map.put_new(action, "to", "$owner")
  defp to_host(action), do: action

  # ---- Persist (validate-before-write, then re-sync; no evolve) -------------

  defp persist(build, new_ast, opts) do
    raw = Jason.encode!(new_ast)
    dry? = Keyword.get(opts, :dry_run) == true

    # Cheap structural gate: it must round-trip and stay a map. The fragment is
    # ours and well-typed, so this is a guard against an accidental bad shape.
    case Jason.decode(raw) do
      {:ok, %{} = decoded} ->
        case added_shape_errors(build, decoded) do
          # A dry run (the Watch preview) is judged exactly like a save – so
          # the row never promises what the tap would refuse – and writes nothing.
          [] when dry? ->
            {:ok,
             %{
               "kind" => Keyword.fetch!(opts, :kind),
               "status" => "preview",
               "summary" => Keyword.fetch!(opts, :summary)
             }}

          [] ->
            {:ok, _updated} = Sandbox.update_build(build, %{raw_code: raw})
            Builds.sync_schedules(build.id, raw)

            {:ok,
             %{
               "kind" => Keyword.fetch!(opts, :kind),
               "status" => "created",
               "summary" => Keyword.fetch!(opts, :summary)
             }}

          errs ->
            Logger.error(
              "AutomationRouter refused a #{Keyword.get(opts, :kind)} automation on build " <>
                "#{build.id}: #{Enum.join(errs, " | ")}"
            )

            {:error, "Could not build a valid automation from that request."}
        end

      _ ->
        {:error, "Could not build a valid automation from that request."}
    end
  rescue
    e ->
      Logger.error("AutomationRouter.persist failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "Could not save the automation."}
  end

  # WHAT THIS WRITE ADDED — not what the build already carried.
  #
  # persist/3's own comment said "validate-before-write" and then validated
  # nothing but the JSON round-trip, because the one validator that would have
  # had an opinion rejected `notify_all` ANYWHERE and this module writes it on
  # purpose. That is fixed at the other end (ActionShapeValidator now asks who
  # can FIRE a platform-owned action, not whether it appears), so the gate can
  # be real.
  #
  # DELTA, not absolute, and the distinction is the whole design: a build made
  # months ago may carry shape complaints this validator has learned since, and
  # refusing to add a reminder to it because of something the router did not
  # write would break a working feature to punish unrelated history. So the
  # errors present BEFORE this write are subtracted; only what this fragment
  # introduced can refuse it. Error strings carry their own path, so a
  # pre-existing complaint about actions.foo cannot mask a new one about
  # actions.auto_act_3.
  #
  # An unreadable prior AST subtracts nothing, which is the safe direction: the
  # fragment is then judged on its own, in a tree we could not read.
  defp added_shape_errors(build, new_ast) do
    before =
      case decode_ast(build) do
        {:ok, old} -> shape_errors(old)
        _ -> MapSet.new()
      end

    new_ast
    |> shape_errors()
    |> Enum.reject(&MapSet.member?(before, &1))
  end

  defp shape_errors(ast) do
    case Autogenesis.ActionShapeValidator.validate(ast) do
      :ok -> MapSet.new()
      {:error, msgs} -> MapSet.new(msgs)
    end
  rescue
    _ -> MapSet.new()
  end

  # ---- Schedule param resolution -------------------------------------------

  # Returns the time-of-day / interval fields to merge onto the entry.
  defp resolve_schedule(spec, tz_offset) do
    case parse_clock(spec["at"]) do
      {:ok, at_minute} ->
        {:ok,
         %{
           "at_minute" => at_minute,
           "tz_offset" => to_int(tz_offset, 0),
           "days" => sanitize_days(spec["days"])
         }
         |> drop_nil_days()}

      :none ->
        case spec["every_minutes"] do
          n when is_integer(n) -> {:ok, %{"every_minutes" => clamp(n)}}
          # No explicit time or interval → default to a daily run.
          _ -> {:ok, %{"every_minutes" => 1440}}
        end
    end
  end

  # "HH:MM" (24h) → minutes since midnight.
  defp parse_clock(s) when is_binary(s) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})$/, String.trim(s)) do
      [_, h, m] ->
        hh = String.to_integer(h)
        mm = String.to_integer(m)

        if hh in 0..23 and mm in 0..59, do: {:ok, hh * 60 + mm}, else: :none

      _ ->
        :none
    end
  end

  defp parse_clock(_), do: :none

  defp sanitize_days(days) when is_list(days) do
    case days |> Enum.filter(&(is_integer(&1) and &1 in 1..7)) |> Enum.uniq() do
      [] -> nil
      list -> list
    end
  end

  defp sanitize_days(_), do: nil

  defp drop_nil_days(%{"days" => nil} = m), do: Map.delete(m, "days")
  defp drop_nil_days(m), do: m

  # ---- Collection grounding -------------------------------------------------

  # Snap the requested collection to a real one the app uses. Scans actions for
  # any "collection" references so a typo/guess maps to the real name.
  defp resolve_collection(ast, requested) do
    known = known_collections(ast)
    req = to_string(requested || "")

    cond do
      known == [] ->
        {:error, "This app has no saved data to attach a reminder to."}

      req in known ->
        {:ok, req}

      true ->
        case nearest(req, known) do
          {match, score} when score >= 0.8 -> {:ok, match}
          _ -> {:error, "I couldn't find a matching data list. Available: #{Enum.join(known, ", ")}."}
        end
    end
  end

  defp known_collections(ast) do
    ast
    |> Map.get("actions", %{})
    |> Map.values()
    |> Enum.flat_map(&collect_collection_names/1)
    |> Enum.uniq()
  end

  defp collect_collection_names(%{} = m) do
    here = case m["collection"] do
      c when is_binary(c) and c != "" -> [c]
      _ -> []
    end

    nested =
      m
      |> Map.values()
      |> Enum.flat_map(fn
        v when is_map(v) -> collect_collection_names(v)
        v when is_list(v) -> Enum.flat_map(v, &collect_collection_names/1)
        _ -> []
      end)

    here ++ nested
  end

  defp collect_collection_names(list) when is_list(list),
    do: Enum.flat_map(list, &collect_collection_names/1)

  defp collect_collection_names(_), do: []

  # ---- AST helpers ----------------------------------------------------------

  defp decode_ast(build) do
    case Jason.decode(build.raw_code || "{}") do
      {:ok, %{} = ast} -> {:ok, ast}
      _ -> {:error, "This app's definition couldn't be read."}
    end
  end

  defp put_in_actions(ast, id, action) do
    actions = Map.get(ast, "actions", %{})
    Map.put(ast, "actions", Map.put(actions, id, action))
  end

  defp update_in_list(ast, key, fun) do
    current = case Map.get(ast, key) do
      l when is_list(l) -> l
      _ -> []
    end

    Map.put(ast, key, fun.(current))
  end

  defp unique_suffix(ast) do
    sched = case Map.get(ast, "scheduled_actions") do
      l when is_list(l) -> length(l)
      _ -> 0
    end

    # Add a clock component so repeated adds in one session don't collide.
    sched + rem(System.system_time(:second), 1000)
  end

  # ---- Misc -----------------------------------------------------------------

  # The day and time as the jobs list says them ("Mondays at 9:00 AM") – one
  # phrasing, `Automations.time_label/2`. This used to say "selected days".
  defp schedule_summary(message, %{"at_minute" => at} = fields) when is_integer(at) do
    "#{message} – #{Autogenesis.Automations.time_label(at, fields["days"])}"
  end

  defp schedule_summary(message, %{"every_minutes" => mins}) do
    "#{message} – every #{mins} min"
  end

  defp schedule_summary(message, _), do: message

  defp clean_message(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> t
    end
  end

  defp clean_message(_), do: nil

  defp clamp(n) when is_integer(n), do: n |> max(@min_minutes) |> min(@max_minutes)
  defp clamp(_), do: 1440

  defp to_int(n, _default) when is_integer(n), do: n
  defp to_int(n, default) when is_binary(n), do: (Integer.parse(n) |> elem_or(default))
  defp to_int(_, default), do: default

  defp elem_or({n, _}, _default), do: n
  defp elem_or(:error, default), do: default

  defp nearest(_id, []), do: nil

  defp nearest(id, candidates) do
    candidates
    |> Enum.map(fn c -> {c, String.jaro_distance(id, c)} end)
    |> Enum.max_by(fn {_c, score} -> score end)
  end

  # ---- Grounding helpers (state keys, derived keys, operators, literals) -----

  defp state_keys(ast),
    do: ast |> Map.get("state", %{}) |> Map.keys() |> Enum.map(&to_string/1)

  defp state_and_derived_keys(ast) do
    derived = ast |> Map.get("derived_keys", %{}) |> Map.keys() |> Enum.map(&to_string/1)
    (state_keys(ast) ++ derived) |> Enum.uniq()
  end

  # Resolve a requested key to a real one (exact, else jaro ≥ 0.8). Strips a
  # leading "$state."/"$." the model may add.
  defp resolve_key(requested, keys) do
    req =
      requested
      |> to_string()
      |> String.replace_prefix("$state.", "")
      |> String.replace_prefix("$.", "")
      |> String.trim()

    cond do
      keys == [] -> {:error, :no_key}
      req in keys -> {:ok, req}
      true ->
        case nearest(req, keys) do
          {match, score} when score >= 0.8 -> {:ok, match}
          _ -> {:error, :no_key}
        end
    end
  end

  defp op_symbol(op) do
    case to_string(op) do
      o when o in ["gte", ">="] -> {:ok, ">="}
      o when o in ["gt", ">"] -> {:ok, ">"}
      o when o in ["lte", "<="] -> {:ok, "<="}
      o when o in ["lt", "<"] -> {:ok, "<"}
      o when o in ["eq", "=="] -> {:ok, "=="}
      o when o in ["neq", "!="] -> {:ok, "!="}
      _ -> {:error, "I didn't understand that comparison."}
    end
  end

  # A literal for the `when` expression. Numbers pass through bare; non-numeric
  # strings are quoted so the ==/!= path compares them as text.
  defp literal(v) when is_number(v), do: {:ok, to_string(v)}
  defp literal(v) when is_boolean(v), do: {:ok, to_string(v)}

  defp literal(v) when is_binary(v) do
    cond do
      match?({_, ""}, Float.parse(v)) -> {:ok, v}
      match?({_, ""}, Integer.parse(v)) -> {:ok, v}
      true -> {:ok, "\"#{v}\""}
    end
  end

  defp literal(_), do: {:error, "I couldn't read the value to compare against."}

  defp strip_q(s), do: String.replace(to_string(s), "\"", "")

  # Turn internal ids ("dose_log", "delete_med") into plain words for any text
  # a person sees.
  defp humanize(id), do: id |> to_string() |> String.replace(["_", "-"], " ") |> String.trim()
  defp humanize_list(items), do: items |> Enum.map(&humanize/1) |> Enum.join(", ")

  defp humanize_minutes(m) when m >= 1440 and rem(m, 1440) == 0, do: unit(div(m, 1440), "day")
  defp humanize_minutes(m) when m >= 60 and rem(m, 60) == 0, do: unit(div(m, 60), "hour")
  defp humanize_minutes(m), do: unit(m, "minute")

  defp unit(1, u), do: "1 #{u}"
  defp unit(n, u), do: "#{n} #{u}s"

  # The row's words, as a host reads them (stress set 4, Sep 30 2026: "When
  # questions changes: notify \"…\"" showed a state key and a verb from code).
  defp effect_label(%{"type" => "notify", "message" => m}), do: "tell you “#{m}”"
  defp effect_label(%{"type" => "notify_all", "message" => m}), do: "tell everyone “#{m}”"
  defp effect_label(%{"type" => "increment_number", "target" => t, "amount" => a}),
    do: "+#{a} to #{humanize(t)}"

  defp effect_label(%{"type" => "decrement_number", "target" => t, "amount" => a}),
    do: "−#{a} from #{humanize(t)}"

  defp effect_label(%{"type" => "update_state", "target" => t}), do: "set #{humanize(t)}"
  defp effect_label(%{"type" => "toggle_boolean", "target" => t}), do: "toggle #{humanize(t)}"
  defp effect_label(%{"type" => "collection_clear", "collection" => c}), do: "clear all #{humanize(c)}"
  defp effect_label(%{"type" => "array_clear", "target" => t}), do: "clear #{humanize(t)}"
  defp effect_label(%{"type" => "clear_state", "target" => t}), do: "clear #{humanize(t)}"
  defp effect_label(%{"type" => "collection_delete", "collection" => c}), do: "remove matching #{humanize(c)}"
  defp effect_label(%{"type" => "page_edit"}), do: "change the page"
  defp effect_label(%{"__auto_label__" => id}), do: "run #{humanize(id)}"
  defp effect_label(%{"type" => t}), do: "run #{humanize(t)}"
  defp effect_label(_), do: "run action"

  # ---- Flash classifier (NON-AST: classify + extract plain params) ----------

  # Renders the user's explicit delivery/cadence choices (set in the UI before
  # submitting) as context the router must consider — e.g. a chosen "every 15
  # min" should inform a scheduled cadence or a monitor's poll interval. Returns
  # "" when none were passed.
  defp delivery_pref_block(opts) do
    channels = Keyword.get(opts, :channels)
    interval = Keyword.get(opts, :poll_interval_minutes)

    lines =
      []
      |> maybe_append(channels && "Deliver via: #{describe_channels(channels)}")
      |> maybe_append(interval && "Desired frequency: #{humanize_interval(interval)}")

    case lines do
      [] ->
        ""

      ls ->
        """

        USER DELIVERY PREFERENCES (the user explicitly chose these in the UI — honor them):
        #{Enum.map_join(ls, "\n", &"  - #{&1}")}
        When the automation has a cadence (scheduled) or a poll interval (monitor),
        match the desired frequency above unless the request clearly states otherwise.
        """
    end
  end

  defp maybe_append(lines, nil), do: lines
  defp maybe_append(lines, false), do: lines
  defp maybe_append(lines, line), do: lines ++ [line]

  defp describe_channels(channels) when is_list(channels) do
    channels
    |> Enum.map(&to_string/1)
    |> Enum.filter(&(&1 in ["in_app", "email", "push"]))
    |> then(&Enum.uniq(["in_app" | &1]))
    |> Enum.map(fn
      "in_app" -> "in-app"
      other -> other
    end)
    |> Enum.join(", ")
  end

  defp describe_channels(_), do: "in-app"

  defp humanize_interval(m) when is_integer(m) and m > 0 do
    cond do
      m < 60 -> "every #{m} minutes"
      m == 60 -> "every hour"
      m == 1440 -> "once a day"
      rem(m, 60) == 0 -> "every #{div(m, 60)} hours"
      true -> "every #{m} minutes"
    end
  end

  defp humanize_interval(_), do: "the app default"

  defp classify(build, prompt, opts) do
    system = """
    You route a host's request about their EVENT PAGE into ONE automation. You
    do NOT write page code — you only emit plain fields, chosen from the page's
    own vocabulary (its values, collections and actions, listed below).

    NOT YOUR JOB, and already handled before you are asked: the event's own
    numbers (who is going, spots left, who hasn't answered), times around the
    event ("the night before", "2 hours before it starts") and the bring list
    ("when someone takes the ice"). You only see what those could not place —
    the page's own data ("when the tally hits 50", "when a new song is added"),
    a repeating schedule ("every Monday"), a one-off delay ("in 2 hours"),
    and outside data (a team's score, a price, a web page).

    NO TRIGGER AT ALL – "add PB sandwiches to the lunch description", "make
    the title bigger" – is kind "now" and nothing else: the host wants the
    event changed now, and it is made the way their own page edits are.

    TRIGGER — pick "kind" (WHEN it happens):
      - "scheduled": on a clock/cadence. "remind me at 8am", "every Monday",
        "every 6 hours".
      - "reminder": ahead of a DATE on a record. "a day before the deadline".
      - "condition": when a stored VALUE crosses a threshold. "when the tally
        reaches 50", "when the kitty hits 0". Set `condition_field` (choose from
        STATE/DERIVED VALUES), `condition_op` (gte|gt|lte|lt|eq|neq), `condition_value`.
      - "becomes": when a RECORD in a collection has a field change TO a specific
        value — "when a task is marked done", "when an order becomes shipped".
        Fires once per that record (its fields are available to the effect). Set
        `collection` (from COLLECTIONS), `becomes_field`, `becomes_value`. Prefer
        this over "condition" when it's a per-item status change, not a total.
      - "on_change": whenever a stored value CHANGES at all (no threshold) —
        "whenever the total updates". Set `change_field` (from STATE/DERIVED
        VALUES). Prefer "condition" when there's a comparison.
      - "once": do something a SINGLE time after a delay. "remind me in 2 hours",
        "close this in 24h", "in 30 minutes". Set `delay_minutes` (minutes from
        now). Use this for relative one-off timing — NOT "every"/"each".
      - "monitor": watch EXTERNAL data (weather, markets, sports, web) or what
        people do on the page. "tell me when the Lakers win", "tell me when
        someone signs the guestbook".

    EFFECT — set "effect" (WHAT it does), grounded in the app's vocabulary:
      - "notify" (default): tell just the current user. Set `message`.
      - "notify_all": tell EVERYONE in the app. Use when the request is group-wide
        — "tell everyone", "announce to the group", "let us all know". Set `message`.
      - "increment" / "decrement": change a number. Set `target` (from STATE
        VALUES) and `amount`.
      - "set_value": set a value. Set `target` (from STATE VALUES) and `value`.
      - "toggle": flip a true/false. Set `target` (from STATE VALUES).
      - "clear": empty everything out. Set `target` to a COLLECTION (delete all
        its rows) or a STATE VALUE (reset it). Use for "delete all", "reset",
        "wipe".
      - "remove_matching": delete the rows in a COLLECTION that match a field.
        Set `collection`, `match_field`, `match_value`. Use for "remove the ones
        that are done".
      - "run_action": run something the app already does. Set `action_ref` to the
        matching ACTION (from ACTIONS). If the action needs a value (e.g. WHICH
        reward), also set `action_args` — an object like {"reward":"coffee"} or a
        single value. Use for "redeem", "archive", etc.
      - "page_edit": change what the page SHOWS — its words, a block's look,
        showing, hiding or moving a block, adding one ("every Monday, set the
        header back to Game night", "in 2 hours, hide the sign-up"). Set
        `edit` to the change as one sentence in the host's words – separate
        changes one per line ("hide the sign-up" / "change the header to
        Closed"). Use this, not set_value, whenever they name something they
        SEE on the page.

    For "scheduled" also set EITHER `at` ("HH:MM" 24-hour) OR `every_minutes`,
    plus optional `days` (1=Mon..7=Sun). For "reminder" also set `collection`
    (from COLLECTIONS), `date_field`, and `lead_minutes` (1 day = 1440).

    Choose ONLY from the listed vocabulary — never invent fields, values, or
    actions.

    If you can't fulfill the request, decide which case applies:
      - Telling whether the trigger happened would need a fresh reading or
        judgment EVERY time — of what someone wrote, said or posted ("if
        someone mentions an allergy", "when a message sounds upset", "if the
        photos look good") → set `needs_judgment` to true and nothing else. A
        value crossing a line, a record's field becoming a fixed value, a
        clock, or an outside number is never that.
      - The request depends on data, events, or actions this app would need to
        ADD (nothing in STATE/VALUES/ACTIONS/COLLECTIONS covers it, and it isn't
        external world data) → set `needs_app_change` to true and leave `error`
        unset. The app itself would have to be evolved.
      - The request is just unclear, ambiguous, or references an unknown
        name/value → set `error` with a short, friendly, non-technical reason.
    First, though, try hard to map the request to the listed vocabulary — don't
    flag needs_app_change for anything the app can already do.
    """

    user_message = """
    APP: #{build.title || "Untitled"}
    COLLECTIONS: #{collections_hint(build)}
    STATE/DERIVED VALUES (for conditions & increment/decrement): #{values_hint(build)}
    ACTIONS (for run_action): #{actions_hint(build)}
  #{delivery_pref_block(opts)}
    USER REQUEST:
    #{prompt}
    """

    tool = %{
      name: "route_automation",
      description: "Emit the routed automation kind and its plain params.",
      input_schema: %{
        type: "object",
        properties: %{
          kind: %{
            type: "string",
            enum: ["monitor", "scheduled", "reminder", "condition", "becomes", "on_change", "once", "now"]
          },
          effect: %{
            type: "string",
            enum: [
              "notify",
              "notify_all",
              "increment",
              "decrement",
              "set_value",
              "toggle",
              "clear",
              "remove_matching",
              "run_action",
              "page_edit"
            ],
            description: "What the automation DOES. Default notify."
          },
          message: %{type: "string"},
          # effect = page_edit
          edit: %{type: "string", description: "The change to what the page shows, in the host's words."},
          # effect = increment/decrement/set_value/toggle/clear
          target: %{type: "string", description: "State value or COLLECTION to change/clear."},
          amount: %{type: "integer"},
          value: %{description: "New value for set_value."},
          # effect = remove_matching
          match_field: %{type: "string"},
          match_value: %{},
          # effect = run_action
          action_ref: %{type: "string", description: "Existing action to run (from ACTIONS)."},
          action_args: %{description: "Fixed values to run the action with, if it needs one — an object like {\"reward\":\"coffee\"} or a single value."},
          # trigger = scheduled
          at: %{type: "string", description: "HH:MM 24-hour, for scheduled clock times."},
          every_minutes: %{type: "integer"},
          days: %{type: "array", items: %{type: "integer"}},
          # trigger = once
          delay_minutes: %{type: "integer", description: "Minutes from now, for a one-shot 'once'."},
          # trigger = reminder
          collection: %{type: "string"},
          date_field: %{type: "string"},
          lead_minutes: %{type: "integer"},
          # trigger = condition
          condition_field: %{type: "string", description: "Value to watch (from STATE/DERIVED VALUES)."},
          condition_op: %{type: "string", enum: ["gte", "gt", "lte", "lt", "eq", "neq"]},
          condition_value: %{},
          # trigger = becomes (per-record field transition, uses `collection`)
          becomes_field: %{type: "string", description: "The record field to watch (e.g. status)."},
          becomes_value: %{description: "The value it changes TO (e.g. \"done\")."},
          # trigger = on_change
          change_field: %{type: "string", description: "STATE/DERIVED value to watch for ANY change."},
          needs_judgment: %{
            type: "boolean",
            description: "TRUE when deciding whether the trigger happened would need a fresh judgment of what someone wrote, said or posted each time it is checked."
          },
          needs_app_change: %{
            type: "boolean",
            description: "TRUE only when the request needs data/events/actions this app doesn't have and would need to be evolved to add — never for anything already in STATE/VALUES/ACTIONS/COLLECTIONS, and never for external world data. Leave error unset when this is true."
          },
          error: %{type: "string"}
        },
        required: ["kind"]
      }
    }

    # `:router_call` stands in for the model in tests, the way `:tool_call`
    # does for EventAlert.read – same arguments, same reply shape.
    call =
      case Keyword.get(opts, :router_call) do
        f when is_function(f, 3) -> f
        _ -> &Autogenesis.AI.tool_call/3
      end

    case call.(system, user_message, tool) do
      {:ok, decision, usage} when is_map(decision) ->
        Autogenesis.NotificationRequest.add_usage_tokens(
          Map.get(usage || %{}, :input_tokens, 0),
          Map.get(usage || %{}, :output_tokens, 0)
        )

        {:ok, decision}

      {:error, _reason} ->
        {:error, "Hmm, I couldn't work that one out. Try describing it a little differently."}
    end
  end

  defp collections_hint(build), do: hint(build, &known_collections/1)
  defp values_hint(build), do: hint(build, &state_and_derived_keys/1)
  defp actions_hint(build), do: hint(build, fn ast -> ast |> Map.get("actions", %{}) |> Map.keys() end)

  defp hint(build, extractor) do
    case Jason.decode(build.raw_code || "{}") do
      {:ok, ast} ->
        case extractor.(ast) do
          [] -> "(none)"
          list -> list |> Enum.map(&to_string/1) |> Enum.join(", ")
        end

      _ ->
        "(none)"
    end
  end

end
