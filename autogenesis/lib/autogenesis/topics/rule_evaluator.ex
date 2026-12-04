defmodule Autogenesis.Topics.RuleEvaluator do
  @moduledoc """
  One per `(topic, params)`. Subscribes to TopicServer change broadcasts,
  loads the relevant notification rules from the database, evaluates each
  against the new value, and fires Notifications.deliver/2 for triggered rules.

  ## Why a separate process from TopicServer?

  - **Separation of concerns**: TopicServer owns fetch + cache. RuleEvaluator
    owns rule evaluation. Easier to test, easier to reason about.

  - **Rule-side throttling**: a rule with `poll_interval_minutes: 60` should
    not fire on every TopicServer update (which could be every 60 seconds).
    The evaluator throttles per rule, honoring the user's chosen cadence.

  - **Independent lifecycle**: TopicServer terminates when idle (no
    subscribers). The evaluator counts as a subscriber, keeping the
    TopicServer alive as long as at least one rule exists. When no rules
    exist for the topic, the evaluator exits and the topic server
    follows shortly after.

  ## Lifecycle

  - Started when the first rule for `(topic, params)` is created (via the
    `subscribe_notification` action, or `Notifications.find_or_create_rule`).
  - Loads its rules from the DB on init.
  - Subscribes to its TopicServer.
  - Evaluates rules on each `:topic_update` message.
  - Refreshes its rule list periodically (every 60s) and on explicit
    `:rules_changed` messages from the Notifications context.
  - Self-terminates if rule list is empty after refresh.
  """

  use GenServer, restart: :transient

  require Logger

  import Ecto.Query

  alias Autogenesis.{Repo, Notifications, Sandbox}
  alias Autogenesis.Notifications.Rule
  alias Autogenesis.Topics
  alias Autogenesis.Notifications.Trigger
  # How often we re-read the rule list from DB (catches new rules /
  # deletions). Lower bound on staleness for newly-created rules.
  @rule_refresh_ms 60_000

  # ====================================================================
  # SUPERVISION
  # ====================================================================

  def child_spec({topic, params}) do
    %{
      id: {__MODULE__, topic, params},
      start: {__MODULE__, :start_link, [{topic, params}]},
      type: :worker,
      restart: :transient,
      shutdown: 5_000
    }
  end

  def start_link({topic, params}) do
    GenServer.start_link(__MODULE__, {topic, params}, name: name_for(topic, params))
  end

  defp name_for(topic, params) do
    {:via, Registry, {Autogenesis.Topics.EvaluatorRegistry, {topic, normalize(params)}}}
  end

  # Structural canonicalization — shared with Topics.Registry.key/2 and
  # every other consumer via TopicParams (was one of six private copies).
  defp normalize(params) when is_map(params), do: Autogenesis.TopicParams.canonical(params)

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc """
  Notify the evaluator that rules may have changed (new rule, deletion).
  Cheap async cast.
  """
  def notify_rules_changed(topic, params) do
    case Registry.lookup(Autogenesis.Topics.EvaluatorRegistry, {topic, normalize(params)}) do
      [{pid, _}] -> GenServer.cast(pid, :rules_changed)
      [] -> :ok
    end
  end

  @doc """
  Start (or get) the evaluator for a topic. Called by Notifications context
  when a new rule is created.
  """
  def ensure_started(topic, params) do
    case Registry.lookup(Autogenesis.Topics.EvaluatorRegistry, {topic, normalize(params)}) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        DynamicSupervisor.start_child(
          Autogenesis.Topics.EvaluatorSupervisor,
          {__MODULE__, {topic, params}}
        )
    end
  end

  # ====================================================================
  # GENSERVER
  # ====================================================================

  @impl GenServer
  def init({topic, params}) do
    # Subscribe to TopicServer changes — this also starts the TopicServer
    # if it isn't running, and keeps it alive (we count as a subscriber).
    # (Return value intentionally read: an unmanaged topic can't be
    # evaluated, so self-terminate rather than run forever seeing nothing.)
    case Topics.subscribe(topic, params, self()) do
      {:ok, _value, _stale} -> :ok
      _ -> :ok
    end

    Process.send_after(self(), :refresh_rules, @rule_refresh_ms)
    # CONDITION-ON-CREATE: a threshold rule created while its condition is
    # ALREADY true never gets a topic_update (the value hasn't changed), so
    # it would sit silent until the data next moved. Evaluate the current
    # value once, right now, so "alert when temp > 30" fires immediately if
    # it's already 32.
    send(self(), :evaluate_now)

    state = %{
      topic: topic,
      params: params,
      rules: load_rules(topic, params),
      # Map of rule_id => last_eval_at (DateTime) for per-rule throttling
      last_evals: %{},
      # Map of rule_id => last_hash for $changed detection
      last_hashes: %{},
      # Map of rule_id => MapSet of event ids already lead-time-alerted, so
      # a launch's T-1h alert fires once, not on every poll inside the window.
      lead_fired: %{},
      # EVENT-ALERTS-PLAN §3.1: rule_id => whether its clauses matched at the
      # last evaluation HERE. Seeded from the persisted `last_matched` and
      # preferred over it afterwards — the rule list is only re-read every
      # minute, and a fire seen here must not be re-fired from a stale row.
      matched: %{}
    }

    if state.rules == [] do
      # No rules to evaluate — shouldn't have started. Self-terminate.
      {:stop, :normal, state}
    else
      Logger.info(
        "RuleEvaluator started for #{topic}/#{inspect(params)} with #{length(state.rules)} rules"
      )

      {:ok, state}
    end
  end

  @impl GenServer
  def handle_info(:evaluate_now, state) do
    case Topics.current_value(state.topic, state.params) do
      {:ok, value, _stale} when not is_nil(value) ->
        {:noreply, run_evaluation(state, value)}

      _ ->
        {:noreply, state}
    end
  catch
    :exit, _ -> {:noreply, state}
  end

  @impl GenServer
  def handle_cast(:rules_changed, state) do
    rules = load_rules(state.topic, state.params)

    if rules == [] do
      Logger.info("RuleEvaluator: no rules left for #{state.topic}/#{inspect(state.params)}; terminating")
      {:stop, :normal, %{state | rules: []}}
    else
      # A rule change (an edit, a new line) re-seeds the crossing from the
      # rows: every evaluation here already persisted its own, so the rows are
      # never behind this map — and an edit that re-armed a rule must win.
      {:noreply, state |> Map.put(:rules, rules) |> Map.put(:matched, %{})}
    end
  end

  # Topic updated → evaluate every rule we own.
  @impl GenServer
  def handle_info({:topic_update, _topic, _params, value, _prev_value}, state) do
    {:noreply, run_evaluation(state, value)}
  end

  # Shared by :topic_update and :evaluate_now.
  defp run_evaluation(state, value) do
    now = DateTime.utc_now()

    {last_evals, last_hashes, lead_fired, matched} =
      Enum.reduce(
        state.rules,
        {state.last_evals, state.last_hashes, state.lead_fired, Map.get(state, :matched, %{})},
        fn rule, {evals_acc, hashes_acc, lead_acc, matched_acc} ->
          {evals_acc, hashes_acc, matched_acc} =
            evaluate_rule(rule, value, now, {evals_acc, hashes_acc, matched_acc}, state.topic)

          # Lead-time alerting (events topic): fire when an event enters the
          # [now, now+lead_minutes] window. Deduped per event id.
          lead_acc = maybe_lead_alert(rule, value, now, lead_acc, state.topic)
          {evals_acc, hashes_acc, lead_acc, matched_acc}
        end
      )

    state
    |> Map.put(:matched, matched)
    |> Map.merge(%{last_evals: last_evals, last_hashes: last_hashes, lead_fired: lead_fired})
  end

  @impl GenServer
  def handle_info(:refresh_rules, state) do
    rules = load_rules(state.topic, state.params)
    Process.send_after(self(), :refresh_rules, @rule_refresh_ms)

    if rules == [] do
      {:stop, :normal, state}
    else
      # Same re-seed as :rules_changed — the minute refresh is how an edit
      # made on another node reaches this one.
      {:noreply, state |> Map.put(:rules, rules) |> Map.put(:matched, %{})}
    end
  end

  # ====================================================================
  # RULE EVALUATION
  # ====================================================================

  defp evaluate_rule(rule, value, now, {evals_acc, hashes_acc, matched_acc}, topic) do
    # Per-rule throttle: respect the user's poll_interval_minutes.
    last_eval = Map.get(evals_acc, rule.id)
    interval_seconds = rule.poll_interval_minutes * 60

    if last_eval && DateTime.diff(now, last_eval, :second) < interval_seconds do
      # Too soon — skip.
      {evals_acc, hashes_acc, matched_acc}
    else
      hash = content_hash(value)
      matched? = trigger_fires?(rule, value, hash, hashes_acc, topic)

      # EVENT-ALERTS-PLAN §3.1 — the same crossing decision the sweeper makes.
      last_matched = Map.get(matched_acc, rule.id, Map.get(rule, :last_matched) == true)
      {fire?, matched} = Trigger.crossing(rule.trigger_clauses, matched?, last_matched)

      matched =
        if fire? do
          # fire/4 persists the crossing in the same write as the hash.
          fire(rule, value, topic, matched: matched)
          Trigger.matched_after_fire(rule, matched)
        else
          if matched != last_matched, do: persist_matched(rule.id, matched)
          matched
        end

      {Map.put(evals_acc, rule.id, now), Map.put(hashes_acc, rule.id, hash),
       Map.put(matched_acc, rule.id, matched)}
    end
  end

  # Only on a change — an evaluation that leaves the crossing where it was
  # costs no write, as it cost none before the crossing existed.
  defp persist_matched(rule_id, matched) do
    from(r in "notification_rules", where: r.id == ^rule_id)
    |> Repo.update_all(set: [last_matched: matched == true])
  rescue
    _ -> :ok
  end

  defp trigger_fires?(rule, value, current_hash, hashes_acc, topic) do
    state = build_state_for_eval(rule, value, topic)
    prev_hash = Map.get(hashes_acc, rule.id) || rule.last_known_value || ""
  
    Trigger.fires?(
      rule.trigger_clauses || [],
      rule.trigger_combinator || "and",
      state,
      current_hash,
      prev_hash
    )
  end

  defp build_state_for_eval(rule, value, topic) do
    target = rule.target_state_key || topic
  
    %{
      topic => value,
      target => value
    }
  end

  @doc """
  Manual "Run now" test-fire from the rules list: fetch the topic's CURRENT
  value and run the full fire path (state write + on_fire effects + delivery),
  exactly as a real trigger would. Returns :ok | {:error, msg}.
  """
  def manual_fire(%Rule{} = rule) do
    case Autogenesis.DataResolver.fetch(rule.topic, rule.params || %{}) do
      {:ok, value} ->
        Autogenesis.AutomationLog.record("run_now", %{
          rule_id: rule.id,
          build_id: rule.build_id,
          user_id: rule.user_id,
          # The sentence, so the host's history names which alert was tested,
          # and whether an RSVP change it carries was held back.
          detail: %{
            "topic" => rule.topic,
            "display_text" => rule.display_text,
            "held_back" => elem(Autogenesis.Notifications.split_on_fire(rule.on_fire_actions), 1) != []
          }
        })

        # A test-fire must not move a baseline rule's anchor, nor count as one.
        fire(rule, value, rule.topic, rebaseline: false, test: true)
        :ok

      {:error, msg} ->
        Autogenesis.AutomationLog.record("run_now", %{
          rule_id: rule.id,
          build_id: rule.build_id,
          user_id: rule.user_id,
          ok: false,
          detail: %{"error" => to_string(msg)}
        })

        {:error, "Couldn't fetch that data right now – try again in a moment."}
    end
  rescue
    e ->
      Logger.error("manual_fire failed for rule #{rule.id}: #{Exception.message(e)}")
      {:error, "Something went wrong running that alert."}
  end

  # ====================================================================
  # LEAD-TIME ALERTS (events topic) — "notify me N minutes before"
  # ====================================================================
  # A rule whose params carry {"lead_minutes": N} over the events topic
  # fires once per event as it crosses into the [now, now+N] window — the
  # thing "launch trackers" actually want and that change-detection ("op":
  # "changed") can't express (the schedule doesn't change; the CLOCK moves
  # toward it). Deduped per event id in the evaluator's lead_fired set, so a
  # T-60m alert fires once, not on every 5-minute poll inside the hour.

  defp maybe_lead_alert(rule, value, now, lead_acc, "events") when is_list(value) do
    lead_minutes = lead_minutes(rule)

    if is_integer(lead_minutes) and lead_minutes > 0 do
      already = Map.get(lead_acc, rule.id, MapSet.new())

      newly_due =
        value
        |> Enum.filter(&event_entering_window?(&1, now, lead_minutes))
        |> Enum.reject(fn ev -> MapSet.member?(already, ev["id"]) end)

      Enum.each(newly_due, fn ev -> fire_lead_alert(rule, ev, now) end)

      updated = Enum.reduce(newly_due, already, fn ev, acc -> MapSet.put(acc, ev["id"]) end)
      Map.put(lead_acc, rule.id, updated)
    else
      lead_acc
    end
  end

  defp maybe_lead_alert(_rule, _value, _now, lead_acc, _topic), do: lead_acc

  defp lead_minutes(%Rule{params: params}) when is_map(params) do
    case params["lead_minutes"] do
      n when is_integer(n) ->
        n

      n when is_binary(n) ->
        case Integer.parse(n) do
          {v, _} -> v
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp lead_minutes(_), do: nil

  defp event_entering_window?(%{"starts_at" => at}, now, lead_minutes) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} ->
        mins = DateTime.diff(dt, now, :minute)
        mins >= 0 and mins <= lead_minutes

      _ ->
        false
    end
  end

  defp event_entering_window?(_ev, _now, _lead), do: false

  defp fire_lead_alert(rule, event, _now) do
    Autogenesis.AutomationLog.record("rule_fire", %{
      rule_id: rule.id,
      build_id: rule.build_id,
      user_id: rule.user_id,
      detail: %{"topic" => "events", "lead" => true, "event" => event["title"]}
    })

    Autogenesis.AutomationLog.mark_rule_fired(rule.id)

    message =
      case event["title"] do
        t when is_binary(t) and t != "" -> "Starting soon: #{t}"
        _ -> rule.display_text || "Upcoming event"
      end

    Notifications.deliver(
      %{
        id: rule.id,
        user_id: rule.user_id,
        build_id: rule.build_id,
        channels: rule.channels,
        display_text: rule.display_text
      },
      %{
        rule_id: rule.id,
        user_id: rule.user_id,
        build_id: rule.build_id,
        topic: "events",
        message: message,
        data: event
      }
    )
  end

  defp fire(rule, value, topic, opts) do
    case Autogenesis.AgentAutomations.for_fire(rule, Keyword.get(opts, :test, false)) do
      {:ok, checked} -> fire_checked(checked, value, topic, opts)
      :skip -> :ok
    end
  end

  defp fire_checked(rule, value, topic, opts) do
    Logger.debug("RuleEvaluator fired: rule=#{rule.id} user=#{rule.user_id} topic=#{topic}")

    # DB observability: every fire is a row, and the rule carries a live
    # last_fired_at / fire_count summary. A Test is not a fire (WALK-LOG
    # journey 4): its own `run_now` row is its history, and counting it here
    # showed the host a second, real-looking firing and "Last told you just
    # now" on an alert whose condition had never been met.
    unless Keyword.get(opts, :test, false) do
      Autogenesis.AutomationLog.record("rule_fire", %{
        rule_id: rule.id,
        build_id: rule.build_id,
        user_id: rule.user_id,
        detail: %{
          "topic" => topic,
          "display_text" => rule.display_text,
          "has_effects" => (rule.on_fire_actions || []) != []
        }
      })

      Autogenesis.AutomationLog.mark_rule_fired(rule.id)
    end

    if is_integer(rule.build_id) do
      # 1. Write to app_state so open clients see the new data, then run any
      #    on_fire actions the rule carries (log to a collection, flip a flag).
      #    nil when nothing was written (see apply_fire/2), and then nothing
      #    is broadcast.
      case apply_fire(rule, value, Keyword.get(opts, :test, false)) do
        nil ->
          :ok

        new_state ->
          # 2. Broadcast to BuildChannel handlers.
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "build_#{rule.build_id}",
            {:state_updated, new_state}
          )
      end
    end

    # 3. Persist the new hash + last_checked_at so the legacy sweeper
    # doesn't re-trigger when it inspects the rule — and the crossing, when
    # this fire came from an evaluation. A manual test-fire passes no
    # `:matched` and leaves it where it was (EVENT-ALERTS-PLAN §3.1).
    hash = content_hash(value)
    now = DateTime.utc_now()

    crossing =
      case Keyword.fetch(opts, :matched) do
        {:ok, matched} -> [last_matched: Trigger.matched_after_fire(rule, matched)]
        :error -> []
      end

    from(r in "notification_rules", where: r.id == ^rule.id)
    |> Repo.update_all(
      set:
        [
          last_checked_at: now,
          last_known_value: hash,
          updated_at: now
        ] ++ crossing
    )

    # 4. Fan out delivery (in-app push + future email/native).
    event = %{
      rule_id: rule.id,
      user_id: rule.user_id,
      build_id: rule.build_id,
      topic: topic,
      message: render_message(rule, value, topic),
      data: value
    }

    Notifications.deliver(
      %{
        id: rule.id,
        user_id: rule.user_id,
        build_id: rule.build_id,
        channels: rule.channels,
        display_text: rule.display_text
      },
      event
    )

    # Baseline rules ("drops 10% from now") re-anchor at the fire-time value
    # so a hovering price can't spam — next fire needs another full move.
    if Keyword.get(opts, :rebaseline, true) do
      Notifications.rebaseline_after_fire(rule, value)
    end
  end

  defp render_message(rule_or_sub, value, topic) do
    case rule_or_sub.message_template do
      template when is_binary(template) and template != "" ->
        interpolate_template(template, value, topic)

      _ ->
        # No template: lead with the rule's own description (the user's words)
        # when available, then the key facts — never just "<topic> alert".
        facts = default_message(topic, value)

        case Map.get(rule_or_sub, :display_text) do
          dt when is_binary(dt) and dt != "" -> "#{dt} — #{facts}"
          _ -> facts
        end
    end
  end
  
  # Substitute ${field} placeholders with values from the event data.
  # Unknown placeholders render as their original text so issues are visible
  # rather than silent (e.g. ${typo_field} stays as ${typo_field}).
  defp interpolate_template(template, value, topic) do
    Regex.replace(~r/\$\{([a-zA-Z_][\w\.]*)\}/, template, fn full, path ->
      resolved = resolve_template_path(path, value, topic)
  
      case resolved do
        nil -> full  # keep the placeholder so the issue is visible
        v -> to_string(v)
      end
    end)
  end
  
  # Resolve a path like "username" or "payload.name" against the event data.
  # For user_activity, the data has a `latest_event` field which is the natural
  # root for these placeholders. For other topics, we resolve against the top
  # level of the data.
  defp resolve_template_path(path, value, "user_activity") do
    parts = String.split(path, ".")
    latest = Map.get(value || %{}, "latest_event") || %{}
    deep_get_template(latest, parts)
  end
  
  defp resolve_template_path(path, value, _topic) do
    parts = String.split(path, ".")
    deep_get_template(value || %{}, parts)
  end
  
  defp deep_get_template(data, []), do: data
  
  defp deep_get_template(data, [key | rest]) when is_map(data) do
    case Map.get(data, key) do
      nil -> nil
      next -> deep_get_template(next, rest)
    end
  end
  
  defp deep_get_template(_data, _keys), do: nil
  
  # Fallback message when no template was set on the rule. Per-topic key
  # facts so the alert is useful on its own ("Weather alert" tells nobody
  # anything).
  defp default_message("user_activity", %{"latest_event" => %{"username" => u}}) when is_binary(u) do
    "#{u} did something"
  end

  defp default_message("weather", %{"temperature" => t, "condition" => c} = v)
       when is_binary(t) do
    city = v["city"]
    place = if is_binary(city) and city != "", do: " in #{city}", else: ""
    "#{t}, #{c}#{place}"
  end

  defp default_message("markets", %{"symbol" => s, "price" => p} = v) when is_binary(s) do
    "#{s} #{p} (#{v["change_pct"] || "—"})"
  end

  defp default_message("sports", %{"away_team" => at, "home_team" => ht} = v)
       when is_binary(at) and is_binary(ht) do
    "#{at} #{v["away_score"]} — #{ht} #{v["home_score"]} (#{v["status"]})"
  end

  defp default_message("news", [first | _]) when is_map(first) do
    first["headline"] || "New stories"
  end

  defp default_message("web_scrape", %{"url" => url}) when is_binary(url) do
    "Page changed: #{url |> String.replace(~r{^https?://}, "") |> String.slice(0, 60)}"
  end
  
  defp default_message(topic, _value), do: "#{topic} alert"

  # ====================================================================
  # APP STATE WRITE (mirrors sweeper logic)
  # ====================================================================

  defp apply_fire(rule, value, test?) do
    build_id = rule.build_id
    target_state_key = rule.target_state_key
    ast = decode_build_ast(build_id)

    # Page actions run INSIDE the state write below because they are state
    # changes; an event action is a platform call and runs outside it. One
    # split, shared with the sweeper — see Notifications.split_on_fire/1.
    {on_fire, events} = Autogenesis.Notifications.split_on_fire(rule.on_fire_actions)
    # A Test sends the alert and leaves the event alone (WALK-LOG journey 4):
    # "When 30 are going, close RSVPs" closed them on the Test tap.
    if events != [] and not test?, do: Autogenesis.Notifications.run_event_actions(rule, events)
    # …and the same for a change to the page: a Test of "when the event is
    # full, change the header" must not change the header.
    on_fire = if test?, do: Enum.reject(on_fire, &match?(%{"type" => "page_edit"}, &1)), else: on_fire

    # EVENT-ALERTS-PLAN §7 R1: an event rule's value is the host-only fact map
    # and never goes into the page's shared state — reached here by a manual
    # "Send me a test" on the desk. Its page actions (if any) still run; with
    # none, nothing is written (nil).
    keep_off? = Autogenesis.Notifications.keeps_facts_off_page?(rule.topic)

    if keep_off? and on_fire == [] do
      nil
    else
      write_fire(build_id, target_state_key, value, on_fire, rule, ast, keep_off?)
    end
  rescue
    e ->
      Logger.error(
        "RuleEvaluator: failed to write app_state for build #{rule.build_id}: #{Exception.message(e)}"
      )

      if Autogenesis.Notifications.keeps_facts_off_page?(rule.topic),
        do: nil,
        else: %{rule.target_state_key => value}
  end

  defp write_fire(build_id, target_state_key, value, on_fire, rule, ast, keep_off?) do
    # Serialized through the per-build writer so a rule fire can't clobber a
    # concurrent user action (and vice versa). We write the fetched value to
    # target_state_key (so on_fire actions can read $state.<target>), recompute
    # derived, then run the rule's on_fire actions — all in one atomic update.
    case Autogenesis.Builds.StateServer.update(build_id, fn stored ->
           ns = if keep_off?, do: stored, else: Map.put(stored, target_state_key, value)

           ns =
             if map_size(ast) > 0,
               do: Autogenesis.ActionExecutor.recompute_derived(ns, ast),
               else: ns

           ns = run_on_fire_actions(on_fire, ns, rule, ast)
           {ns, ns}
         end) do
      {:ok, new_state} -> new_state
      {:error, _} when keep_off? -> nil
      {:error, _} -> %{target_state_key => value}
    end
  end

  # Run the rule's on_fire actions server-side (as the rule's owner). Effects
  # (toasts) are dropped — these run headless; the broadcast of new_state covers
  # the data update. Triggers are suppressed to avoid surprise cascades.
  defp run_on_fire_actions([], state, _rule, _ast), do: state

  defp run_on_fire_actions(actions, state, rule, ast) when is_list(actions) do
    ctx = %{
      "caller_id" => rule.user_id,
      "build_id" => rule.build_id,
      "ast" => ast,
      "suppress_triggers" => true,
      # Trusted automation context — authorizes notify_all/notify_contact.
      "automation" => true
    }

    # Per-action isolation + observability: one failing effect neither kills
    # the others nor goes unrecorded. Successes leave a pre-read RECEIPT in
    # the owner's History ("⚡ Set mood to sad — When BTC drops 10%"), so a
    # page/app that changed by itself is never a mystery.
    Enum.reduce(actions, state, fn action, acc ->
      if is_map(action) do
        try do
          {ns, _effects} = Autogenesis.ActionExecutor.execute(action, acc, ctx)
          desc = describe_effect(action)

          Autogenesis.AutomationLog.record("rule_effect", %{
            rule_id: rule.id,
            build_id: rule.build_id,
            user_id: rule.user_id,
            detail: %{"action" => desc, "type" => action["type"]}
          })

          receipt =
            case rule.display_text do
              t when is_binary(t) and t != "" -> "⚡ #{desc} — #{t}"
              _ -> "⚡ #{desc}"
            end

          Notifications.log_automation(rule.build_id, rule.user_id, receipt)
          ns
        rescue
          e ->
            msg = Exception.message(e)
            Logger.error("RuleEvaluator: on_fire action failed for rule #{rule.id}: #{msg}")

            Autogenesis.AutomationLog.record("rule_effect", %{
              rule_id: rule.id,
              build_id: rule.build_id,
              user_id: rule.user_id,
              ok: false,
              detail: %{"type" => action["type"], "error" => String.slice(msg, 0, 250)}
            })

            Autogenesis.AutomationLog.mark_rule_error(rule.id, msg)
            acc
        end
      else
        acc
      end
    end)
  rescue
    e ->
      Logger.error("RuleEvaluator: on_fire actions failed for rule #{rule.id}: #{Exception.message(e)}")
      state
  end

  defp run_on_fire_actions(_other, state, _rule, _ast), do: state

  # Human line for receipts/logs — Automations already knows how to describe
  # an action; fall back to the raw type.
  defp describe_effect(action) do
    case Autogenesis.Automations.describe_action(action) do
      desc when is_binary(desc) and desc != "" -> desc
      _ -> to_string(action["type"] || "automation ran")
    end
  rescue
    _ -> to_string(action["type"] || "automation ran")
  end

  defp decode_build_ast(build_id) do
    case Sandbox.get_build!(build_id).raw_code do
      code when is_binary(code) and code not in ["", "bad_code"] ->
        case Jason.decode(code) do
          {:ok, ast} -> ast
          _ -> %{}
        end

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  # ====================================================================
  # RULE LOADING
  # ====================================================================

  defp load_rules(topic, params) do
    # We need rules whose topic AND normalized params match. We can't easily
    # do JSONB equality with normalized params via Ecto, so we filter in Elixir
    # after a topic-only DB filter. Paused rules are excluded — when the last
    # enabled rule for this series pauses, the refresh loop sees [] and the
    # evaluator self-terminates (resume re-ensures it).
    db_rules =
      from(r in Rule, where: r.topic == ^topic and r.enabled == true, select: r)
      |> Repo.all()

    target_norm = normalize(params)

    Enum.filter(db_rules, fn r ->
      normalize(r.params || %{}) == target_norm
    end)
  end

  # ====================================================================
  # HASHING (matches TopicServer / sweeper)
  # ====================================================================

  # Change-detection hash — shared with Topics.Server + the sweeper via
  # TopicParams, including the %{"content_hash" => _} self-hash convention
  # (web_scrape hashes normalized page text; hashing the wrapper would
  # re-introduce the volatile-URL/timestamp false fires the provider
  # filtered out).
  defp content_hash(value), do: Autogenesis.TopicParams.content_hash(value)
end
