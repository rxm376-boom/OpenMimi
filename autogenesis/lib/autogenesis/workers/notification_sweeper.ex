defmodule Autogenesis.Workers.NotificationSweeper do
  @moduledoc """
  Polls due notification rules every minute. On trigger:
    1. Writes resolved data into the build's app_state under target_state_key
       (so the miniapp's UI shows the new value).
    2. Broadcasts {:state_updated, new_state} on "build_<id>" — the existing
       BuildChannel handler picks it up and pushes to open clients live.
    3. Calls Notifications.deliver/2 to fan out to the user channel
       (notification_delivered push) and any future delivery channels
       (email, native push).

  Trigger expressions:
    - "$changed"  — fires when the resolved data's content hash differs from
                    the last poll. Generic across all topics.
    - any Abacus expression — fires when it evaluates to true. The resolved
                              data is exposed under both:
                                $state.<topic>.<field>
                                $state.<target_state_key>.<field>
                              so the LLM's expression resolves regardless of
                              which naming convention it picked.
  """

  use Oban.Worker, queue: :default, unique: [period: 59]

  import Ecto.Query
  require Logger

  alias Autogenesis.{Repo, DataResolver, Notifications, ActionExecutor, Sandbox}
  alias Autogenesis.Notifications.Trigger

  @max_concurrent_users 50
  @task_timeout_ms 5_000

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now()
    rules = load_due_rules(now)

    if rules == [] do
      :ok
    else
      Logger.info("Sweeper: checking #{length(rules)} due rules")

      grouped = Enum.group_by(rules, fn r -> {r.topic, r.params} end)

      Enum.each(grouped, fn {{topic, params}, subscriptions} ->
        case DataResolver.fetch(topic, params) do
          {:ok, live_data} ->
            evaluate_user_batch(topic, live_data, subscriptions, now)

          {:error, reason} ->
            Logger.error(
              "Sweeper: fetch failed for topic=#{topic} params=#{inspect(params)}: #{inspect(reason)}"
            )

            # Still bump last_checked_at so we don't spin on a broken upstream
            # every minute. We don't update last_known_value — when the
            # upstream recovers, the next poll evaluates from the old known
            # value, which is the correct behavior.
            Enum.each(subscriptions, fn sub -> update_timestamp_only(sub.id, now) end)
        end
      end)

      :ok
    end
  end

  # ====================================================================
  # LOAD
  # ====================================================================

  @doc """
  Evaluate ONE build's `event` rules now, off the back of a change to the event
  rather than the poll clock. See `Autogenesis.Workers.EventRules`.

  Deliberately the same path the poll takes — the same load shape, the same
  grouped fetch, the same `process_subscription/5` — because two lanes deciding
  when an alert fires would eventually disagree about it, and the host who
  wrote the alert is the last person able to work out why.

  One difference, and it is on purpose: a fetch failure here does NOT bump
  `last_checked_at`. The poll owns that clock, and a push that quietly deferred
  the backstop would turn a transient upstream failure into a rule that goes
  quiet.
  """
  def sweep_build(build_id) when is_integer(build_id) do
    now = DateTime.utc_now()

    case load_event_rules(build_id) do
      [] ->
        :ok

      rules ->
        rules
        |> Enum.group_by(fn r -> {r.topic, r.params} end)
        |> Enum.each(fn {{topic, params}, subscriptions} ->
          case DataResolver.fetch(topic, params) do
            {:ok, live_data} ->
              evaluate_user_batch(topic, live_data, subscriptions, now)

            {:error, reason} ->
              Logger.info(
                "EventRules: fetch failed for build #{build_id}: #{inspect(reason)} — leaving it to the poll"
              )
          end
        end)
    end
  end

  def sweep_build(_), do: :ok

  # The rules a push evaluates: this build's, on the event topic, enabled, and
  # WITHOUT the due-time filter — the whole point is that something happened
  # before the clock said to look.
  defp load_event_rules(build_id) do
    rules_query()
    |> where(
      [r],
      r.build_id == ^build_id and r.topic == ^Autogenesis.EventFacts.topic() and
        r.enabled == true
    )
    |> Repo.all()
  end

  defp load_due_rules(now) do
    skipped_topics = Autogenesis.Providers.managed_topic_list()

    rules_query()
    |> where(
      [r],
      (is_nil(r.last_checked_at) or
         datetime_add(r.last_checked_at, r.poll_interval_minutes, "minute") <= ^now) and
        r.topic not in ^skipped_topics and
        r.enabled == true
    )
    |> Repo.all()
  end

  # The one selected shape, shared by the poll and the push. Two copies of this
  # list would drift the moment a field is added, and the symptom would be a
  # rule that behaves differently depending on which lane looked at it.
  defp rules_query do
    from(r in "notification_rules",
      select: %{
        id: r.id,
        user_id: r.user_id,
        build_id: r.build_id,
        topic: r.topic,
        params: r.params,
        trigger_clauses: r.trigger_clauses,
        trigger_combinator: r.trigger_combinator,
        agent_grant_id: r.agent_grant_id,
        shape: r.shape,
        fire_count: r.fire_count,
        target_state_key: r.target_state_key,
        last_known_value: r.last_known_value,
        message_template: r.message_template,
        display_text: r.display_text,
        on_fire_actions: r.on_fire_actions,
        channels: r.channels,
        # Baseline anchor ("drops 10% from now") — rebaseline_after_fire
        # uses its presence to decide whether to re-anchor after a fire.
        baseline: r.baseline,
        # EVENT-ALERTS-PLAN §3.1 — whether the clauses matched last time.
        last_matched: r.last_matched
      }
    )
  end

  # ====================================================================
  # EVALUATE
  # ====================================================================

  defp evaluate_user_batch(topic, live_data, subscriptions, now) do
    current_hash = uniform_hash(live_data)

    subscriptions
    |> Task.async_stream(
      fn sub -> process_subscription(sub, topic, live_data, current_hash, now) end,
      max_concurrency: @max_concurrent_users,
      timeout: @task_timeout_ms,
      on_timeout: :kill_task
    )
    |> Stream.run()
  end

  defp process_subscription(sub, topic, live_data, current_hash, now) do
    matched? = trigger_fires?(sub, topic, live_data, current_hash)

    # EVENT-ALERTS-PLAN §3.1: fire on the crossing, not on every look while
    # the condition holds. Stored in the same write as the hash either way.
    {fire?, matched} = Trigger.crossing(sub.trigger_clauses, matched?, Map.get(sub, :last_matched))

    if fire? do
      handle_trigger(sub, topic, live_data, current_hash, now, matched)
    else
      update_rule_state(sub.id, current_hash, now, matched)
    end
  rescue
    e ->
      Logger.error("Sweeper: subscription #{sub.id} crashed: #{Exception.message(e)}")
      # On error we DON'T overwrite last_known_value — leave the rule in a
      # state where the next poll has a chance to recover from the old value.
      update_timestamp_only(sub.id, now)
  end

  # Decide whether a rule fires. Two modes:
  #   - "$changed" sentinel: pure hash comparison, no expression evaluation.
  #   - Abacus expression:   inject pseudo state, evaluate, check truthiness.
  defp trigger_fires?(sub, topic, live_data, current_hash) do
    state = %{
      topic => live_data,
      (sub.target_state_key || topic) => live_data
    }

    Trigger.fires?(
      sub.trigger_clauses || [],
      sub.trigger_combinator || "and",
      state,
      current_hash,
      sub.last_known_value
    )
  end


  # ====================================================================
  # TRIGGER HANDLING
  # ====================================================================
  # Three things happen on trigger:
  #   1. Write resolved data into build's app_state under target_state_key.
  #   2. Broadcast {:state_updated, new_state} on build_<id> — picked up by
  #      the existing BuildChannel handle_info clause, no new handler needed.
  #   3. Call Notifications.deliver, which fans out to user channel (and
  #      later email / native push as those are added).

  defp handle_trigger(sub, topic, live_data, current_hash, now, matched) do
    case Autogenesis.AgentAutomations.for_fire(sub, false) do
      {:ok, checked} -> fire_checked(checked, topic, live_data, current_hash, now, matched)
      :skip -> update_timestamp_only(sub.id, now)
    end
  end

  defp fire_checked(sub, topic, live_data, current_hash, now, matched) do
    Logger.info(
      "🔔 Sweeper trigger: rule=#{sub.id} user=#{sub.user_id} build=#{sub.build_id} topic=#{topic}"
    )

    if is_integer(sub.build_id) do
      # 1. Write to app_state (+ run any on_fire actions) and capture the result.
      #    nil when there was nothing to write (an event rule with no page
      #    actions — see write_to_app_state/2), and then nothing is broadcast.
      case write_to_app_state(sub, live_data) do
        nil ->
          :ok

        new_state ->
          # 2. Broadcast for any open build channels.
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "build_#{sub.build_id}",
            {:state_updated, new_state}
          )
      end
    end

    # Fan out delivery. Buildless/global rules skip the app-state write above
    # but use the same persisted notification delivery path.
    event = %{
      rule_id: sub.id,
      user_id: sub.user_id,
      build_id: sub.build_id,
      topic: topic,
      message: render_message(sub, live_data, topic),
      data: live_data
    }

    Notifications.deliver(
      %{
        id: sub.id,
        user_id: sub.user_id,
        build_id: sub.build_id,
        channels: sub.channels,
        display_text: sub.display_text
      },
      event
    )

    # DB observability (mirrors RuleEvaluator.fire/3).
    Autogenesis.AutomationLog.record("rule_fire", %{
      rule_id: sub.id,
      build_id: sub.build_id,
      user_id: sub.user_id,
      detail: %{
        "topic" => topic,
        "display_text" => sub.display_text,
        "has_effects" => (sub.on_fire_actions || []) != [],
        "via" => "sweeper"
      }
    })

    Autogenesis.AutomationLog.mark_rule_fired(sub.id)

    # Baseline rules re-anchor at the fire-time value (mirrors RuleEvaluator).
    Notifications.rebaseline_after_fire(sub, live_data)

    # 4. Persist new last_known_value so we don't re-fire on the same hash —
    #    and the crossing, except that a re-anchored baseline has a NEW
    #    threshold the current value does not meet, so it is armed again.
    update_rule_state(sub.id, current_hash, now, Trigger.matched_after_fire(sub, matched))
  end

  defp render_message(rule_or_sub, value, topic) do
    template = rule_or_sub.message_template

    if is_binary(template) and template != "" do
      Trigger.render_message(template, value, topic)
    else
      # No template: prefer the rule's own description over "Alert fired".
      case Map.get(rule_or_sub, :display_text) do
        dt when is_binary(dt) and dt != "" -> dt
        _ -> Trigger.render_message(template, value, topic)
      end
    end
  end

  defp write_to_app_state(sub, value) do
    build_id = sub.build_id
    target_state_key = sub.target_state_key

    # Page actions run INSIDE the state write because they are state changes;
    # an event action is a platform call and has no business in there. One
    # split, shared with RuleEvaluator — see Notifications.split_on_fire/1.
    {on_fire, events} = Notifications.split_on_fire(sub.on_fire_actions)
    if events != [], do: Notifications.run_event_actions(sub, events)

    if Notifications.keeps_facts_off_page?(sub.topic) do
      write_page_actions_only(sub, on_fire)
    else
      write_fetched_value(sub, build_id, target_state_key, value, on_fire)
    end
  end

  # EVENT-ALERTS-PLAN §7 R1: an event rule's value is the host-only fact map,
  # and writing it under a key of the SHARED page state published it to every
  # guest. The page never reads it. Only the rule's page actions (if any) touch
  # state; with none, nothing is written and nothing is broadcast (nil).
  defp write_page_actions_only(_sub, []), do: nil

  defp write_page_actions_only(sub, on_fire) do
    ast = decode_build_ast(sub.build_id)

    case Autogenesis.Builds.StateServer.update(sub.build_id, fn stored ->
           ns = run_on_fire_actions(on_fire, stored, sub, ast)
           {ns, ns}
         end) do
      {:ok, new_state} -> new_state
      {:error, _} -> nil
    end
  rescue
    e ->
      Logger.error("Sweeper: page actions failed for rule #{sub.id}: #{Exception.message(e)}")
      nil
  end

  defp write_fetched_value(sub, build_id, target_state_key, value, on_fire) do
    # Read-modify-write under app_state. User actions writing OTHER keys at
    # the same time lose only if they race exactly on this call; last-write-
    # wins is acceptable here because the sweeper writes to a key dedicated
    # to sweeper output (the LLM is instructed to use a separate target_state_key).
    ast = decode_build_ast(build_id)

    # Serialized through the per-build writer (no clobbering concurrent user
    # actions); derived keys recompute for parity with the other write paths.
    # on_fire actions then run server-side in the SAME update.
    case Autogenesis.Builds.StateServer.update(build_id, fn stored ->
           ns = Map.put(stored, target_state_key, value)

           ns =
             if map_size(ast) > 0,
               do: ActionExecutor.recompute_derived(ns, ast),
               else: ns

           ns = run_on_fire_actions(on_fire, ns, sub, ast)
           {ns, ns}
         end) do
      {:ok, new_state} -> new_state
      {:error, _} -> %{target_state_key => value}
    end
  rescue
    e ->
      Logger.error(
        "Sweeper: failed to write app_state for build #{sub.build_id}: #{Exception.message(e)}"
      )

      # Fall back to a single-key map so the broadcast still surfaces the
      # new value — open clients will at least see it. Persistence is lost
      # for this cycle; next successful poll recovers.
      %{sub.target_state_key => value}
  end

  # Run the rule's on_fire actions server-side (rule owner). Effects dropped;
  # triggers suppressed. Mirrors RuleEvaluator.run_on_fire_actions — including
  # its per-action DB observability + owner-facing History receipts.
  defp run_on_fire_actions([], state, _sub, _ast), do: state

  defp run_on_fire_actions(actions, state, sub, ast) when is_list(actions) do
    ctx = %{
      "caller_id" => sub.user_id,
      "build_id" => sub.build_id,
      "ast" => ast,
      "suppress_triggers" => true,
      # Trusted automation context — authorizes notify_all/notify_contact.
      "automation" => true
    }

    Enum.reduce(actions, state, fn action, acc ->
      if is_map(action) do
        try do
          {ns, _effects} = ActionExecutor.execute(action, acc, ctx)
          desc = describe_effect(action)

          Autogenesis.AutomationLog.record("rule_effect", %{
            rule_id: sub.id,
            build_id: sub.build_id,
            user_id: sub.user_id,
            detail: %{"action" => desc, "type" => action["type"]}
          })

          receipt =
            case sub.display_text do
              t when is_binary(t) and t != "" -> "⚡ #{desc} — #{t}"
              _ -> "⚡ #{desc}"
            end

          Notifications.log_automation(sub.build_id, sub.user_id, receipt)
          ns
        rescue
          e ->
            msg = Exception.message(e)
            Logger.error("Sweeper: on_fire action failed for rule #{sub.id}: #{msg}")

            Autogenesis.AutomationLog.record("rule_effect", %{
              rule_id: sub.id,
              build_id: sub.build_id,
              user_id: sub.user_id,
              ok: false,
              detail: %{"type" => action["type"], "error" => String.slice(msg, 0, 250)}
            })

            Autogenesis.AutomationLog.mark_rule_error(sub.id, msg)
            acc
        end
      else
        acc
      end
    end)
  rescue
    e ->
      Logger.error("Sweeper: on_fire actions failed for rule #{sub.id}: #{Exception.message(e)}")
      state
  end

  defp run_on_fire_actions(_other, state, _sub, _ast), do: state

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
  # PERSISTENCE
  # ====================================================================

  defp update_rule_state(rule_id, hash, now, matched) do
    from(r in "notification_rules", where: r.id == ^rule_id)
    |> Repo.update_all(
      set: [
        last_checked_at: now,
        last_known_value: to_string(hash || ""),
        last_matched: matched == true,
        updated_at: now
      ]
    )
  end

  defp update_timestamp_only(rule_id, now) do
    from(r in "notification_rules", where: r.id == ^rule_id)
    |> Repo.update_all(set: [last_checked_at: now, updated_at: now])
  end

  # ====================================================================
  # HASHING
  # ====================================================================
  # Uniform content hash for any resolved data shape. Lets the sweeper
  # detect change for weather/markets/sports without each resolver having
  # to remember to emit a content_hash field.

  # Values that carry their own change-detection hash (web_scrape: hash of
  # NORMALIZED page text) use it directly — hashing the raw value would
  # re-introduce the volatile-URL false fires the provider filtered out.
  defp uniform_hash(%{"content_hash" => h}) when is_binary(h) and h != "", do: h

  defp uniform_hash(data) do
    :crypto.hash(:sha256, :erlang.term_to_binary(canonicalize(data)))
    |> Base.encode16(case: :lower)
  end

  defp canonicalize(map) when is_map(map) do
    map
    |> Enum.map(fn {k, v} -> {to_string(k), canonicalize(v)} end)
    |> Enum.sort()
  end

  defp canonicalize(list) when is_list(list), do: Enum.map(list, &canonicalize/1)
  defp canonicalize(other), do: other

  # ====================================================================
  # KEY STRINGIFICATION
  # ====================================================================
  # ====================================================================
  # app_state may come back from Sandbox.Store with mixed atom/string keys
  # depending on how it was last written. Normalize to strings so Map.put
  # below merges cleanly without creating duplicate-keyed maps.

end
