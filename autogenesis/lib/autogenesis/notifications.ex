defmodule Autogenesis.Notifications do
  @moduledoc """
  Notifications context.

  Public API:
    - `find_or_create_rule/1` — used by the `subscribe_notification` action
      (eager rule creation from on_mount) and by the menu translator.
    - `list_for_user/1`       — for the notifications menu UI.
    - `list_for_build/1`      — for showing rules attached to a build.
    - `delete_rule/2`         — user-initiated rule removal (authorized).
    - `translate_prompt_to_rule/3` — LLM-driven menu translation.
    - `deliver/2`             — fan-out to delivery channels. Currently only
      :in_app (PubSub on user channel). Email/push slot in here later.

  All other modules should go through this context, not directly to the schema.
  """

  import Ecto.Query
  require Logger
  alias Autogenesis.Repo
  alias Autogenesis.Notifications.Rule
  alias Autogenesis.Topics.RuleEvaluator
  alias Autogenesis.Providers
  alias Autogenesis.Notifications.Trigger

  @user_activity_target_key "live_activity"

  # Effect verbs the translator may ground into on_fire_actions. Defined at the
  # top of the module because it is read in translate_global_prompt_to_rule/4
  # (via `in @rule_effects`) far above ground_rule_effect/2 — a module attribute
  # read before its definition evaluates to nil, which made `x in @rule_effects`
  # crash with "Enumerable not implemented for Atom".
  @rule_effects ~w(set_value increment decrement toggle clear run_action event_action)

  # ====================================================================
  # EVENT ACTIONS — a host's own alert opening a platform door
  # ====================================================================
  #
  # An alert's `on_fire_actions` have always been able to change the PAGE:
  # set a value, increment, toggle, clear, run an action declared in the tree.
  # What they could not do is touch anything the platform owns, because those
  # are Manager verbs and there is nothing in the AST to ground them against.
  #
  # `event_action` is that door, and it is deliberately narrow: three verbs
  # (`Manager.alert_verbs/0`), off until the host turns the `alerts` family on,
  # and never anything that SPEAKS. A threshold typed once and translated once
  # may open the RSVPs or let the next person in; it may not send words to
  # guests in the host's name.

  @doc """
  EVENT-ALERTS-PLAN §7 R1 — does a fired rule on this topic keep its fetched
  value OUT of the page's shared state?

  Every other topic writes what it fetched under `target_state_key`, because
  the page reads it there (the weather card shows the new forecast). The
  `event` topic's value is the host-only fact map — who has not answered,
  what people need, and now who has answered by name — and the page never
  reads it: it is not an AST fetch. Written into shared state it was pushed
  to every guest's socket. Both fire paths ask this one question.
  """
  def keeps_facts_off_page?(topic), do: topic == Autogenesis.EventFacts.topic()

  @doc """
  Split a rule's `on_fire_actions` into `{page_actions, event_actions}`.

  The two run in different places and must not be mixed: page actions run
  inside the serialized state write (they ARE state changes), and an event
  action is a platform call that has no business inside that write. Both fire
  paths — the sweeper's poll and the RuleEvaluator's push — split with this one
  function, because two copies of the partition would eventually disagree about
  which half a new effect belongs to.
  """
  def split_on_fire(on_fire) do
    on_fire
    |> List.wrap()
    |> Enum.split_with(fn
      %{"type" => "event_action"} -> false
      _ -> true
    end)
  end

  @doc """
  Run the event actions on a fired rule, in owner context, through the same
  `Manager.run/4` a desk tap goes through — so it is logged the same way and
  shows up in "What Mimi did" like everything else that acted.

  Four gates, all of which must hold: the effect names a verb on the allow-list,
  the rule's owner is a host of this event, the master act switch is on, and the
  `alerts` family is on. Anything else is a silent no-op — an alert that cannot
  act must still be able to TELL, so this never fails the delivery.
  """
  def run_event_actions(rule, on_fire) do
    {_page, events} = split_on_fire(on_fire)

    verbs =
      for %{"verb" => v} <- events,
          is_binary(v),
          Autogenesis.Manager.alert_verb?(v),
          do: v

    with [_ | _] <- verbs,
         build_id when is_integer(build_id) <- Map.get(rule, :build_id),
         %{} = build <- Autogenesis.Sandbox.get_build(build_id),
         true <- Autogenesis.Sandbox.host?(build, Map.get(rule, :user_id)),
         true <- Autogenesis.Manager.acts?(Autogenesis.Manager.settings_for(build), "alerts") do
      Enum.each(verbs, fn verb ->
        case Autogenesis.Manager.run(build, verb, %{}, auto: true) do
          {:ok, summary} ->
            Logger.info("Alert #{Map.get(rule, :id)} ran #{verb}: #{summary}")

          {:error, reason} ->
            Logger.info("Alert #{Map.get(rule, :id)} could not run #{verb}: #{inspect(reason)}")
        end
      end)
    else
      _ -> :ok
    end

    :ok
  rescue
    e ->
      Logger.warning("Alert event actions crashed: #{Exception.message(e)}")
      :ok
  end

  # ====================================================================
  # CRUD
  # ====================================================================

  @doc """
  Find an existing rule with the same semantic content, or create a new one.
  Returns `{:ok, rule, :existing | :created}` so the caller can react
  differently (e.g. not toast "Subscribed!" twice).
  """
  def find_or_create_rule(attrs) do
    # ONE fetch series per LOGICAL subscription: rule params go through the
    # same canonicalizer the live widget bridge uses ("btc" == "BTC" == one
    # TopicServer, one dedup identity). Central here so every entry point —
    # both NL translators AND the structured subscribe path — converges.
    attrs = canonicalize_rule_attrs(attrs)

    key =
      Rule.compute_dedup_key(%{
        topic: attrs[:topic] || attrs["topic"],
        params: attrs[:params] || attrs["params"] || %{},
        clauses:
          Rule.dedup_clauses(
            attrs[:trigger_clauses] || attrs["trigger_clauses"] || [],
            attrs[:baseline] || attrs["baseline"]
          ),
        combinator: attrs[:trigger_combinator] || attrs["trigger_combinator"] || "and",
        target: attrs[:target_state_key] || attrs["target_state_key"] || "live_data"
      })
  
    user_id = attrs[:user_id] || attrs["user_id"]
    build_id = attrs[:build_id] || attrs["build_id"]
  
    result =
      case get_existing_rule(user_id, build_id, key) do
        nil ->
          case %Rule{} |> Rule.changeset(attrs) |> Repo.insert() do
            {:ok, rule} ->
              {:ok, rule, :created}
  
            {:error, %Ecto.Changeset{errors: [dedup_key: _]} = _cs} ->
              existing = get_existing_rule(user_id, build_id, key)
              {:ok, existing, :existing}
  
            {:error, cs} ->
              {:error, cs}
          end
  
        existing ->
          # PAUSED STAYS PAUSED. subscribe_notification re-runs on every app
          # open (on_mount) and on parameterized re-subscribes, so treating a
          # match as "turn it back on" silently reactivated alerts the user
          # had deliberately paused. Only the explicit toggle re-enables.
          {:ok, existing, :existing}
      end

    # NEW: if the rule was successfully created (or already existed) AND
    # its topic is managed by a TopicServer, ensure the RuleEvaluator is
    # running and tell it to refresh its rule list.
    case result do
      {:ok, rule, _status} ->
        if Providers.managed?(rule.topic, rule.params || %{}) do
          case RuleEvaluator.ensure_started(rule.topic, rule.params || %{}) do
            {:ok, pid} ->
              Logger.info(
                "find_or_create_rule: RuleEvaluator ready (#{inspect(pid)}) for " <>
                  "#{rule.topic}/#{inspect(rule.params)}"
              )

              RuleEvaluator.notify_rules_changed(rule.topic, rule.params || %{})

            {:error, reason} ->
              # Previously this return value was discarded, so a crash in the
              # evaluator (or the TopicServer it subscribes to) failed silently:
              # the rule saved, the channel replied OK, but nothing ever fired.
              Logger.error(
                "find_or_create_rule: RuleEvaluator failed to start for " <>
                  "#{rule.topic}/#{inspect(rule.params)}: #{inspect(reason)}"
              )
          end
        else
          Logger.info(
            "find_or_create_rule: topic #{inspect(rule.topic)} is unmanaged " <>
              "(params=#{inspect(rule.params)}) – no evaluator started"
          )

          maybe_flag_unevaluable(rule)
        end

      _ ->
        :noop
    end

    result
  end

  # THE MANAGED-BY-NAME vs MANAGED-BY-PARAMS HOLE. The sweeper skips a rule
  # by TOPIC NAME (Providers.managed_topic_list), while an evaluator starts
  # only when Providers.managed?/2 — which is PARAMS-dependent — is true.
  # A rule whose params fall in the gap (feed without a url, web_extract
  # without fields, user_activity with an uncoercible build_id, events with
  # a bad kind) gets NO evaluator AND is skipped by the sweeper: it exists,
  # shows in the user's alert list, and never fires — silently. Rather than
  # leave it dead, pause it with a reason the Alerts tab surfaces (the same
  # "open Alerts to fix" affordance evolve-revalidation already uses), so
  # the failure is visible instead of invisible.
  defp maybe_flag_unevaluable(%Rule{} = rule) do
    if rule.topic in Providers.managed_topic_list() and rule.enabled and is_nil(rule.paused_reason) do
      rule
      |> Ecto.Changeset.change(%{
        enabled: false,
        paused_reason:
          "This alert's settings are incomplete, so it can't run yet. Open it in Alerts to finish setting it up."
      })
      |> Repo.update()

      Logger.warning(
        "find_or_create_rule: paused unevaluable #{rule.topic} rule #{rule.id} " <>
          "(params=#{inspect(rule.params)}) instead of leaving it silently dead"
      )
    end

    :ok
  rescue
    _ -> :ok
  end

  # user_activity params carry runtime-injected extras (exclude_user_id) the
  # canonicalizer would strip — pass through untouched. Unknown topics too.
  defp canonicalize_rule_attrs(attrs) do
    topic = attrs[:topic] || attrs["topic"]
    params = attrs[:params] || attrs["params"] || %{}

    canonical =
      if topic == "user_activity" do
        params
      else
        Autogenesis.DataResolver.topic_key_params(topic, params) || params
      end

    cond do
      canonical == params -> attrs
      Map.has_key?(attrs, :params) -> Map.put(attrs, :params, canonical)
      true -> Map.put(attrs, "params", canonical)
    end
  end

  defp get_existing_rule(user_id, nil, key) do
    Repo.one(
      from(r in Rule,
        where: r.user_id == ^user_id and is_nil(r.build_id) and r.dedup_key == ^key,
        limit: 1
      )
    )
  end

  defp get_existing_rule(user_id, build_id, key) do
    Repo.get_by(Rule, user_id: user_id, build_id: build_id, dedup_key: key)
  end

  def list_for_user(user_id) do
    from(r in Rule, where: r.user_id == ^user_id, order_by: [desc: r.inserted_at])
    |> Repo.all()
  end

  # ====================================================================
  # PAUSE / RESUME
  # ====================================================================

  @doc """
  Pause or resume a rule (owner only). Pausing keeps the row — history,
  labels, and dedup identity survive — but every evaluation path skips it.
  Resuming re-ensures the RuleEvaluator (it may have self-terminated while
  the series had no enabled rules).
  """
  def set_rule_enabled(rule_id, user_id, enabled) when is_boolean(enabled) do
    case Repo.get(Rule, rule_id) do
      nil ->
        {:error, :not_found}

      %Rule{user_id: ^user_id} = rule ->
        # Manually re-enabling also clears a system pause flag — the user has
        # decided the rule is fine as-is.
        changes =
          if enabled,
            do: [enabled: true, paused_reason: nil],
            else: [enabled: false]

        case rule |> Ecto.Changeset.change(changes) |> Repo.update() do
          {:ok, updated} ->
            if Providers.managed?(updated.topic, updated.params || %{}) do
              if enabled do
                RuleEvaluator.ensure_started(updated.topic, updated.params || %{})
              end

              RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})
            end

            {:ok, updated}

          {:error, cs} ->
            {:error, cs}
        end

      _ ->
        {:error, :unauthorized}
    end
  end

  # ====================================================================
  # EDITING
  # ====================================================================
  # Two tiers, and NOT every rule supports every tier:
  #
  #   STRUCTURED — cadence, labels, and threshold values. Always available
  #     for cadence/labels; threshold editing only exists for clauses whose
  #     `right` side is a literal ($changed rules have nothing to tweak).
  #
  #   SEMANTIC — free-text re-translation through the same LLM as creation,
  #     seeded with the existing rule. Only available when the build's AST
  #     is intact (a failed/empty build can't be re-translated against).
  #
  # In BOTH tiers, `topic` and `target_state_key` are immutable: the app's
  # UI binds the target key, and the topic decides which evaluator family
  # owns the rule — changing those is "make a new alert", not an edit.
  # user_activity params are runtime-injected and never user-editable.

  @structured_editable ~w(poll_interval_minutes trigger_clauses trigger_combinator display_text message_template channels)

  @doc """
  Editability metadata for a rule, for the client to show/hide controls.
  `build_ok?` — whether the rule's build has a decodable AST (precomputed
  by the caller; semantic editing needs it).
  """
  def editability(%Rule{} = rule, build_ok?) do
    threshold_clauses =
      (rule.trigger_clauses || [])
      |> Enum.with_index()
      |> Enum.filter(fn {c, _i} -> threshold_editable_clause?(c) end)
      |> Enum.map(fn {_c, i} -> i end)

    %{
      "interval" => true,
      "labels" => true,
      "threshold_clauses" => threshold_clauses,
      "semantic" => build_ok?
    }
  end

  defp threshold_editable_clause?(%{"op" => op, "right" => right})
       when op in ~w(eq neq lt lte gt gte contains),
       do: is_number(right) or is_binary(right)

  defp threshold_editable_clause?(_), do: false

  @doc """
  STRUCTURED edit (owner only). Accepts ONLY #{inspect(@structured_editable)};
  anything else (topic, target_state_key, params, …) returns
  `{:error, {:immutable_fields, [...]}}`. Clauses are re-validated; for
  user_activity rules, action-id references are checked against the build.
  """
  def update_rule(rule_id, user_id, attrs) when is_map(attrs) do
    case Repo.get(Rule, rule_id) do
      nil ->
        {:error, :not_found}

      %Rule{user_id: ^user_id} = rule ->
        illegal = Map.keys(attrs) |> Enum.map(&to_string/1) |> Kernel.--(@structured_editable)

        if illegal != [] do
          {:error, {:immutable_fields, illegal}}
        else
          apply_rule_update(rule, attrs)
        end

      _ ->
        {:error, :unauthorized}
    end
  end

  defp apply_rule_update(rule, attrs) do
    new_clauses = attrs["trigger_clauses"] || rule.trigger_clauses || []

    with :ok <- Trigger.validate_clauses(new_clauses),
         :ok <- validate_clause_action_ids(rule, new_clauses) do
      case rule |> Rule.changeset(rearm_on_new_line(rule, attrs)) |> Repo.update() do
        {:ok, updated} ->
          if Providers.managed?(updated.topic, updated.params || %{}) do
            RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})
          end

          {:ok, updated}

        {:error, %Ecto.Changeset{errors: errors} = cs} ->
          if Keyword.has_key?(errors, :dedup_key) do
            {:error, :duplicate_rule}
          else
            {:error, cs}
          end
      end
    end
  end

  # EVENT-ALERTS-PLAN §8 follow-up: a rule whose LINE changes through these
  # edit paths (no preview, so nobody was told what is true right now) is
  # stored as already matching. It then fires on the next real crossing, and
  # never on the very next look merely because the new line is already met —
  # lowering "20 going" to 15 while 18 are going is not news to the host who
  # just typed it. `Watch` re-seeds from the facts instead, and says so.
  defp rearm_on_new_line(%Rule{trigger_clauses: old}, %{"trigger_clauses" => new} = attrs)
       when new != old,
       do: Map.put(attrs, "last_matched", true)

  defp rearm_on_new_line(_rule, attrs), do: attrs

  defp validate_clause_action_ids(%Rule{topic: "user_activity"} = rule, clauses) do
    case Autogenesis.Sandbox.get_build!(rule.build_id) do
      build -> Trigger.validate_action_ids(clauses, build)
    end
  rescue
    Ecto.NoResultsError -> {:error, "build no longer exists"}
  end

  defp validate_clause_action_ids(_rule, _clauses), do: :ok

  @doc """
  SEMANTIC edit (owner only): re-translate the rule from a free-text change
  request, seeded with the current rule, and update IN PLACE (same id, same
  history). Topic and target are pinned to the existing rule; a translation
  that lands on a different topic is rejected with `:topic_change_not_allowed`
  (the right move there is creating a new alert). user_activity params are
  preserved verbatim (they carry runtime-injected ids).
  """
  def edit_rule_via_prompt(rule_id, user_id, prompt) when is_binary(prompt) do
    case Repo.get(Rule, rule_id) do
      nil ->
        {:error, :not_found}

      %Rule{user_id: ^user_id} = rule ->
        case fetch_editable_build(rule.build_id) do
          {:ok, build} -> do_edit_via_prompt(rule, build, prompt)
          {:error, _} = err -> err
        end

      _ ->
        {:error, :unauthorized}
    end
  end

  defp fetch_editable_build(build_id) do
    build = Autogenesis.Sandbox.get_build!(build_id)

    case build.raw_code do
      code when is_binary(code) and code not in ["", "bad_code"] -> {:ok, build}
      _ -> {:error, :not_editable}
    end
  rescue
    Ecto.NoResultsError -> {:error, :not_editable}
  end

  defp do_edit_via_prompt(rule, build, prompt) do
    framed = """
    The user is EDITING an existing alert, not creating a new one.

    EXISTING ALERT:
      description: #{rule.display_text || "(none)"}
      topic: #{rule.topic}
      target_state_key: #{rule.target_state_key}
      params: #{Jason.encode!(rule.params || %{})}
      trigger_clauses: #{Jason.encode!(rule.trigger_clauses || [])}
      trigger_combinator: #{rule.trigger_combinator}
      poll_interval_minutes: #{rule.poll_interval_minutes}

    USER'S CHANGE REQUEST: #{prompt}

    Keep the same topic and target_state_key. Apply only the requested change;
    carry everything else over from the existing alert.
    """

    case llm_translate(build, framed) do
      {:ok, parsed} ->
        cond do
          parsed["topic"] != rule.topic ->
            {:error, :topic_change_not_allowed}

          true ->
            clauses = parsed["trigger_clauses"] || []
            combinator = parsed["trigger_combinator"] || rule.trigger_combinator || "and"

            # Params: user_activity keeps its runtime-injected params verbatim;
            # other topics may move (e.g. "make it Tokyo instead") — fall back
            # to the old params when the translator returns none.
            new_params =
              if rule.topic == "user_activity" do
                rule.params || %{}
              else
                case parsed["params"] do
                  p when is_map(p) and map_size(p) > 0 -> p
                  _ -> rule.params || %{}
                end
              end

            with :ok <- Trigger.validate_clauses(clauses),
                 :ok <- Trigger.validate_action_ids(clauses, build) do
              attrs = %{
                "params" => new_params,
                "trigger_clauses" => clauses,
                "trigger_combinator" => combinator,
                "poll_interval_minutes" =>
                  parsed["poll_interval_minutes"] || rule.poll_interval_minutes,
                "display_text" => parsed["display_text"] || rule.display_text,
                "message_template" => parsed["message_template"] || rule.message_template
              }

              old_params = rule.params || %{}

              case rule |> Rule.changeset(rearm_on_new_line(rule, attrs)) |> Repo.update() do
                {:ok, updated} ->
                  # A system-paused rule the user just re-worded comes back to
                  # life — then is immediately re-validated against the build,
                  # so a still-broken effect re-pauses (with a fresh note)
                  # rather than firing into the void.
                  updated =
                    if is_binary(updated.paused_reason) and updated.paused_reason != "" do
                      case updated
                           |> Ecto.Changeset.change(enabled: true, paused_reason: nil)
                           |> Repo.update() do
                        {:ok, revived} ->
                          revalidate_rules_for_build(updated.build_id)
                          revived

                        _ ->
                          updated
                      end
                    else
                      updated
                    end

                  # The rule may have moved to a different {topic, params}
                  # series — wake the new series and let the old one notice
                  # the departure.
                  if Providers.managed?(updated.topic, updated.params || %{}) do
                    RuleEvaluator.ensure_started(updated.topic, updated.params || %{})
                    RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})
                  end

                  if old_params != (updated.params || %{}) and
                       Providers.managed?(rule.topic, old_params) do
                    RuleEvaluator.notify_rules_changed(rule.topic, old_params)
                  end

                  {:ok, updated}

                {:error, %Ecto.Changeset{errors: errors} = cs} ->
                  if Keyword.has_key?(errors, :dedup_key) do
                    {:error, :duplicate_rule}
                  else
                    {:error, cs}
                  end
              end
            end
        end

      {:error, _} = err ->
        err
    end
  end

  def list_for_build(build_id) do
    from(r in Rule, where: r.build_id == ^build_id, order_by: [desc: r.inserted_at])
    |> Repo.all()
  end

  @doc """
  RUNNING-PLAN §3: this viewer's own alerts on this build that have fired
  lately — the input to the desk concern that renders them.

  ONE LIST, TWO AUTHORS. A host who asked to be told when twenty people say
  yes should not have to check a second surface to find out that they have.
  The delivery still goes out; this is the persistent record beside Mimi's own
  concerns, exactly as `Care.sweep/2` pushes a watcher concern the desk also
  shows.
  """
  def recently_fired(build_id, user_id, days \\ 3)

  def recently_fired(build_id, user_id, days) when is_integer(build_id) and is_integer(user_id) do
    cutoff = DateTime.utc_now() |> DateTime.add(-days * 86_400, :second)

    from(r in Rule,
      where:
        r.build_id == ^build_id and r.user_id == ^user_id and not is_nil(r.last_fired_at) and
          r.last_fired_at > ^cutoff,
      order_by: [desc: r.last_fired_at],
      limit: 5
    )
    |> Repo.all()
    |> Enum.map(fn r ->
      %{
        id: r.id,
        text: presence(r.display_text) || "Your alert fired",
        asked: presence(r.source_prompt),
        at: r.last_fired_at,
        ok: is_nil(r.last_error)
      }
    end)
  rescue
    _ -> []
  end

  def recently_fired(_, _, _), do: []

  defp presence(s) when is_binary(s), do: if(String.trim(s) == "", do: nil, else: String.trim(s))
  defp presence(_), do: nil

  @doc """
  Remove ALL of this user's rules for a given (topic, build) — used for
  "replace" subscription semantics where a control (e.g. a city dropdown) means
  the user is SWITCHING parameters, not accumulating subscriptions.

  Only deletes the USER's rule rows. Each affected (topic, params) evaluator is
  notified to refresh; a shared TopicServer keeps running for other users and
  self-terminates only when ITS rule list is empty. We never stop a server here.
  """
  def replace_user_rules(user_id, build_id, topic) do
    rules =
      Repo.all(
        from(r in Rule,
          where: r.user_id == ^user_id and r.build_id == ^build_id and r.topic == ^topic
        )
      )

    Enum.each(rules, fn rule ->
      case Repo.delete(rule) do
        {:ok, _} ->
          if Providers.managed?(rule.topic, rule.params || %{}) do
            RuleEvaluator.notify_rules_changed(rule.topic, rule.params || %{})
          end

        _ ->
          :ok
      end
    end)

    :ok
  end

  @doc """
  Delete a rule, only if it's owned by user_id. Returns :ok or {:error, reason}.
  """
  def delete_rule(rule_id, user_id) do
    case Repo.get(Rule, rule_id) do
      nil ->
        {:error, :not_found}
  
      %Rule{user_id: ^user_id} = rule ->
        case Repo.delete(rule) do
          {:ok, _} ->
            # If the topic is TopicServer-managed, tell the evaluator a rule
            # left. It'll refresh and self-terminate if no rules remain.
            if Providers.managed?(rule.topic, rule.params || %{}) do
              RuleEvaluator.notify_rules_changed(rule.topic, rule.params || %{})
            end
  
            :ok
  
          {:error, cs} ->
            {:error, cs}
        end
  
      _ ->
        {:error, :unauthorized}
    end
  end

  # ====================================================================
  # DELIVERY
  # ====================================================================
  # The sweeper calls deliver/2 when a rule's trigger fires. We fan out to
  # all enabled channels. Adding email/push later is purely additive: add
  # a function and reference it from the channel list.

  @doc """
  Deliver a fired-rule event. Persists a notification_deliveries row,
  then broadcasts to enabled channels (in-app push by default).
  
  `event` is a map with at least:
    %{rule_id, build_id, user_id, topic, message, data}
  """
  def deliver(rule, event) do
    if steward_recipient?(Map.get(event, :user_id), event, "deliver") do
      :ok
    else
      # A sender that NAMES its category keeps it (PUBLIC-MEMORIES-PLAN: a
      # friend's new memory is "friends_memories", which is neither the
      # person's own event nor activity on one they are in, and needs its own
      # switch). Everything else is derived, as it always was.
      event = Map.put(event, :category, Map.get(event, :category) || category_of(event))

      # THE IN-APP SWITCH IS THE SERVER'S TOO (PRODUCT-FLOW "Switches that do
      # more than they say"). It used to filter only the list on the device
      # that read it, while the badge counted every row – a 3 over an empty
      # list, on every device. A muted category still keeps its row (history,
      # and what the other channels point at), written already read so no
      # badge counts it, and no live in-app copy is broadcast.
      in_app_muted? = in_app_muted?(Map.get(event, :user_id), event.category)
      event = if in_app_muted?, do: Map.put_new(event, :read_at, DateTime.utc_now()), else: event

      # PERSON-MUTE (Sep 18 2026): from somebody this person muted, it still
      # lands – as a row written already read, which is no badge, and a
      # pre-read row goes in-app only, which is no push and no email. The
      # sender names who it is from; `critical` + `build_id` let a change of
      # plan through to somebody committed to that event.
      event =
        if Autogenesis.PersonMutes.silence?(Map.get(event, :user_id), Map.get(event, :from_user_ids),
             critical: Map.get(event, :critical) == true,
             build_id: Map.get(event, :build_id)
           ),
           do: Map.put_new(event, :read_at, DateTime.utc_now()),
           else: event

      delivery = persist_delivery(event)
      enriched_event = enrich_event(event, delivery)

      {channels, fallback?} = channels_for(rule, event)
      channels = if in_app_muted?, do: List.delete(channels, :in_app), else: channels

      # A sender's DIGEST news (`HostNotify`): a host with no app gets it in
      # the day's one email (`Workers.HostDigest`) rather than one each.
      channels =
        if fallback? and Map.get(rule, :digest) == true and :email in channels do
          Autogenesis.Workers.HostDigest.keep(event.user_id, Map.get(event, :build_id), Map.get(event, :message) || "")
          List.delete(channels, :email)
        else
          channels
        end
      enriched_event = Map.put(enriched_event, :email_fallback, fallback?)
      Enum.each(channels, fn channel -> dispatch(channel, rule, enriched_event) end)
      :ok
    end
  end

  defp in_app_muted?(user_id, category) when is_integer(user_id) and is_binary(category) do
    case Repo.get(Autogenesis.Accounts.User, user_id) do
      %Autogenesis.Accounts.User{} = user -> Autogenesis.Accounts.notification_channel_muted?(user, category, "in_app")
      _ -> false
    end
  rescue
    _ -> false
  end

  defp in_app_muted?(_, _), do: false

  # NOBODY READS THE STEWARD'S BELL (Sep 2026). The platform's steward account
  # (`Accounts.steward!/0`) owns every event kept as a memory after its host
  # left, so every door that tells "the hosts" — HostNotify, HostNews, Care,
  # the countdown, an automation log — would otherwise write it a delivery row
  # (and try a push and an email) for ever, a table growing with nothing
  # behind it. Both delivery doors (`deliver/2`, `reach_out/2`) stop here, at
  # the one point every sender passes; `UserNotifier` refuses its address and
  # `Push` never finds a device for it, as a second line.
  defp steward_recipient?(user_id, event, door) do
    if Autogenesis.Accounts.steward_id?(user_id) do
      Autogenesis.Funnel.track("notification_suppressed", %{
        build_id: Map.get(event, :build_id),
        props: %{"reason" => "steward", "door" => door, "topic" => to_string(Map.get(event, :topic) || Map.get(event, :category) || "")}
      })

      true
    else
      false
    end
  rescue
    _ -> false
  end

  # ── REACH (Sep 2026): the owner's rule ─────────────────────────────────────
  #
  # "All messages, from Mimi, the host, or other community members should
  # reach push just as any other app does. In-app and push, and if the user
  # doesn't have the app installed, then email as the backup."
  #
  # Before this, every delivery was IN-APP ONLY unless its sender remembered to
  # ask for more — and even a sender that asked for push was silenced by a
  # default that treated push as off for every category nobody had switched
  # on. So the countdown, a host's blast, a change of plan, a waitlist "you're
  # in" and a join request all sat in a bell nobody was looking at.
  #
  #   * in-app — always: the History row and the badge are the record.
  #   * push   — always, subject only to the person's own "off" for the
  #              category and their quiet hours.
  #   * email  — when the person has NO APP (no registered device, or push is
  #              not configured on this server), or when the sender explicitly
  #              asked for email (a host's alert set to email).
  #
  # A pre-read row (`read_at` set — an automation LOG) is a record, not a
  # message, and stays in-app only.
  #
  # The same test `ChatDelivery` has applied to the event chat since it was
  # built; `reach_out/2` is this rule for the senders that keep their own
  # in-app surface (direct messages, friend requests, invites).
  defp channels_for(rule, event) do
    log? = not is_nil(Map.get(event, :read_at))
    pick_channels(Map.get(rule, :channels), log?, not log? and has_app?(event.user_id))
  end

  @doc """
  The rule itself, pure: `{channels, email_is_a_fallback?}` from the sender's
  requested channels, whether this is a pre-read log, and whether the person
  has the app.
  """
  def pick_channels(requested, log?, has_app?) do
    chosen =
      case requested do
        list when is_list(list) -> list |> Enum.map(&channel_atom/1) |> Enum.reject(&is_nil/1)
        _ -> []
      end

    cond do
      log? -> {[:in_app], false}
      :email in chosen -> {[:in_app, :push, :email], false}
      has_app? -> {[:in_app, :push], false}
      true -> {[:in_app, :push, :email], true}
    end
  end

  @doc """
  Does this person have the app, as far as delivery is concerned: a registered
  device, on a server that can actually push. Without push configured nobody
  has the app — the same call `ChatDelivery` makes, so email covers them.
  """
  def has_app?(user_id) when is_integer(user_id),
    do: Autogenesis.Push.configured?() and Autogenesis.Reach.push?(user_id)

  def has_app?(_), do: false

  # A fallback email is a stand-in for a push, and pushes come in bursts — a
  # busy event can say six things in an hour. Held per person per event, so an
  # inbox gets the gist rather than every beat; the in-app row carries the
  # rest.
  @fallback_emails_per_hour 6

  @doc """
  WHAT YOU DID, KEPT (owner, Sep 29 2026): an invitation or a friend request
  answered leaves a line in the person's own Alerts – "You joined Lincoln
  Robotics – invited by Sam", "You ignored Sam's friend request". The asks
  themselves are drawn from their own lists while they wait and leave those
  lists once answered, so without this nothing said what happened. A row
  written already read: a record, not a message, so it is in-app only (no
  push, no email, no badge – the one rule's own reading of a pre-read row).
  """
  def record_history(user_id, message, data \\ %{}, category \\ "app_activity")
      when is_integer(user_id) and is_binary(message) do
    deliver(
      %{id: nil, user_id: user_id, build_id: nil, channels: ["in_app"]},
      %{
        rule_id: nil,
        origin: :mine,
        user_id: user_id,
        build_id: nil,
        topic: "history",
        category: category,
        message: message,
        data: Map.put(data, "history", true),
        read_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
    )
  rescue
    e ->
      Logger.warning("Notifications.record_history failed for user #{user_id}: #{Exception.message(e)}")
      :ok
  end

  @doc """
  THE RULE for a message whose in-app half already has its own surface — a
  direct message (the thread + DM badge), a friend request, an invite (the
  alerts feed lists those from their own tables, so a delivery row would show
  them twice). Push now, email instead when there is no app. No History row.

  `m`: `%{category, title, body}` plus optional `:build_id`, `:tag` (collapse
  key), `:data` (push routing), `:throttle` (the fallback email's key, default
  per event), `:subject`.
  """
  def reach_out(user_id, %{category: _, title: _, body: body} = m)
      when is_integer(user_id) and is_binary(body) do
    user = Autogenesis.Accounts.get_user!(user_id)

    if Autogenesis.Accounts.steward?(user) do
      steward_recipient?(user_id, m, "reach_out")
    else
      reach_out_to(user, m)
    end

    :ok
  rescue
    e ->
      Logger.warning("Notifications.reach_out failed for user #{user_id}: #{Exception.message(e)}")
      :ok
  end

  def reach_out(_, _), do: :ok

  # PERSON-MUTE: from somebody this person muted, nothing is pushed or
  # mailed – the message, the invite, the request are still in their own
  # lists, which is the whole of "silent".
  defp reach_out_to(%{id: user_id} = user, %{from_user_id: from} = m) when is_integer(from) do
    if Autogenesis.PersonMutes.silence?(user_id, from),
      do: :ok,
      else: reach_out_to(user, Map.delete(m, :from_user_id))
  end

  defp reach_out_to(%{id: user_id} = user, %{category: category, title: title, body: body} = m) do
    # UX-AUDIT-2 M1: during quiet hours the push WAITS for the window to end
    # (`Workers.HeldPush`); it used to be skipped outright.
    # UX-AUDIT-4 H2: the push's words carry no web address (`push_text/1`);
    # the email below keeps the body whole.
    {push_title, push_body} = {push_text(title), push_text(body)}

    cond do
      Autogenesis.Accounts.notification_channel_muted?(user, category, "push") ->
        :ok

      quiet_hours_now?(user) ->
        Autogenesis.Workers.HeldPush.hold(user, push_title, push_body,
          tag: m[:tag],
          data: m[:data],
          link: push_link(m[:build_id]),
          category: category
        )

      true ->
        Autogenesis.Push.notify(user_id, push_title, push_body, tag: m[:tag], data: m[:data], link: push_link(m[:build_id]))
    end

    unless has_app?(user_id) do
      fallback_email(user, category, Map.get(m, :subject) || email_subject(body, title, body), body,
        build_id: m[:build_id],
        throttle: m[:throttle],
        ics: m[:ics],
        why: m[:why],
        from_mimi: Autogenesis.Attribution.from_mimi?(m[:data])
      )
    end

    :ok
  end

  defp fallback_email(user, category, subject, body, opts) do
    key = opts[:throttle] || {:fallback_email, user.id, opts[:build_id] || 0}

    cond do
      not Autogenesis.Reach.email?(user) -> :ok
      Autogenesis.Accounts.notification_channel_muted?(user, category, "email") -> :ok
      not Autogenesis.SpamGuard.allow?(key, [{@fallback_emails_per_hour, 3600}]) -> :ok
      not Autogenesis.SpamGuard.allow?({:notification_email, user.id}, [{email_cap_per_day(), 86_400}]) -> :ok
      true ->
        unsubscribe_url =
          AutogenesisWeb.Endpoint.url() <> "/eu/" <> Autogenesis.Accounts.email_unsubscribe_token(user, category)

        case Autogenesis.Accounts.UserNotifier.deliver_notification(
               user.email,
               subject,
               body,
               unsubscribe_url,
               [header_image: Autogenesis.ShareCard.email_image_url(opts[:build_id])] ++
                 Keyword.merge(
                   account_email_opts(user.id, opts[:build_id], nil, body),
                   Enum.reject(Keyword.take(opts, [:ics, :why, :from_mimi]), fn {_k, v} -> is_nil(v) end)
                 )
             ) do
          {:error, reason} -> Autogenesis.Reach.note_email_failure(user.id, inspect(reason))
          _ -> :ok
        end
    end
  rescue
    e -> Logger.warning("fallback email failed: #{inspect(e)}")
  end
  
  @doc """
  Record a History entry for an in-app automation that ran but didn't itself
  send a notification (e.g. a scheduled clear, an increment). Keeps the History
  tab a complete log of automation activity.
  """
  def log_automation(build_id, user_id, message)
      when is_integer(build_id) and is_integer(user_id) and is_binary(message) do
    deliver(
      %{id: nil, user_id: user_id, build_id: build_id},
      %{
        rule_id: nil,
        origin: :mine,
        user_id: user_id,
        build_id: build_id,
        topic: "automation",
        message: message,
        data: %{},
        # Pre-read: automation activity is a LOG, not a nag — it appears in the
        # app's History but never bumps an unread badge.
        read_at: DateTime.utc_now()
      }
    )
  end

  def log_automation(_, _, _), do: :ok

  # Notification category for per-channel preferences + Timeline grouping.
  #
  # RUNNING-PLAN: "event" was missing, and its absence was a live trap. Mimi's
  # own manager — a concern, a countdown, a change notice — has no rule behind
  # it, so `origin_of/1` read it as `:mine` and it landed in "my_alerts", the
  # category whose label is "Alerts, reminders and automations you set up". A
  # host who muted that was silencing their event manager without being told,
  # and had no way to mute the two independently.
  #
  # The test is who AUTHORED it, which is the same axis "Runs by itself" sorts
  # its rows by: a rule the host wrote is theirs; anything the platform says
  # about an event is the event's.
  defp category_of(event) do
    cond do
      # A rule_id means a person set this up. Without one, and when the
      # notification is not somebody ELSE's activity (origin :others, which
      # stays "app_activity"), a build_id means the platform is speaking about
      # this person's own event.
      origin_of(event) == :mine and is_nil(Map.get(event, :rule_id)) and
          is_integer(Map.get(event, :build_id)) ->
        "event"
      origin_of(event) == :mine -> "my_alerts"
      true -> "app_activity"
    end
  end

  defp origin_of(event) do
    case Map.get(event, :origin) do
      o when o in [:mine, :others] -> o
      _ -> if Map.get(event, :rule_id), do: :mine, else: :others
    end
  end

  defp persist_delivery(event) do
    attrs = %{
      user_id: event.user_id,
      rule_id: Map.get(event, :rule_id),
      build_id: Map.get(event, :build_id),
      topic: Map.get(event, :topic),
      message: Map.get(event, :message) || "Alert",
      data:
        normalize_data(Map.get(event, :data))
        |> Map.put("category", Map.get(event, :category) || category_of(event)),
      # Usually nil (an unread alert); automation logs pass a timestamp so they
      # land pre-read and never bump an unread badge.
      read_at: Map.get(event, :read_at),
      inserted_at: DateTime.utc_now()
    }
  
    case %Autogenesis.Notifications.Delivery{}
        |> Autogenesis.Notifications.Delivery.insert_changeset(attrs)
        |> Repo.insert() do
      {:ok, delivery} ->
        delivery
  
      {:error, cs} ->
        Logger.error("Notifications.deliver: persist failed: #{inspect(cs.errors)}")
        nil
    end
  end
  
  # `data` can be anything from the event. We unwrap into a map so the
  # schema's :map type accepts it. Mirrors the dispatch_event payload
  # wrapping pattern from the sandbox.
  defp normalize_data(nil), do: %{}
  defp normalize_data(m) when is_map(m), do: m
  defp normalize_data(other), do: %{"value" => other}
  
  defp enrich_event(event, nil), do: event
  defp enrich_event(event, %Autogenesis.Notifications.Delivery{} = delivery) do
    Map.put(event, :delivery_id, delivery.id)
  end

  @doc """
  Recent notifications for a user, newest first.
  
    - `before_id`: paginate by passing the last seen id; returns rows with
      `id < before_id`. Omit on first page.
    - `limit`: cap at 50 per page.
  
  Returns a list of %Delivery{}.
  """
  def list_recent(user_id, before_id \\ nil, limit \\ 30) do
    import Ecto.Query
  
    base =
      from(d in Autogenesis.Notifications.Delivery,
        where: d.user_id == ^user_id,
        order_by: [desc: d.inserted_at, desc: d.id],
        limit: ^min(limit, 50)
      )
  
    query =
      if before_id do
        from(d in base, where: d.id < ^before_id)
      else
        base
      end
  
    Repo.all(query)
  end
  
  @doc """
  Cheap unread count via the partial index. Used by the badge.
  """
  def unread_count(user_id) do
    import Ecto.Query
  
    from(d in Autogenesis.Notifications.Delivery,
      where: d.user_id == ^user_id and is_nil(d.read_at),
      select: count(d.id)
    )
    |> Repo.one()
  end
  
  @doc """
  Mark a single notification read. Idempotent: re-marking an already-read
  row is a no-op.
  
  Returns {:ok, delivery} or {:error, :not_found / :unauthorized}.
  """
  def mark_read(delivery_id, user_id) do
    import Ecto.Query

    # A host's browser and their agent can acknowledge the same delivery
    # concurrently. The first read timestamp is the lasting receipt.
    pending =
      from d in Autogenesis.Notifications.Delivery,
        where: d.id == ^delivery_id and d.user_id == ^user_id and is_nil(d.read_at),
        select: d

    case Repo.update_all(pending, set: [read_at: DateTime.utc_now()]) do
      {1, [delivery]} -> {:ok, delivery}
      {0, _} -> get_delivery(delivery_id, user_id)
    end
  end

  @doc """
  Fetch one delivery, scoped to its recipient (wrong user → :not_found, like
  mark_read, so existence can't be probed). The read path behind ACTIONABLE
  notifications: the server re-reads the delivery it issued rather than
  trusting ids a client sends alongside it.
  """
  def get_delivery(delivery_id, user_id) do
    case Repo.get(Autogenesis.Notifications.Delivery, delivery_id) do
      %Autogenesis.Notifications.Delivery{user_id: ^user_id} = d -> {:ok, d}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Stamp an ACTIONABLE notification (Phase 6r2: a join request) as handled —
  merges `"handled" => resolution` into the delivery's data so the inline
  buttons render settled everywhere the alert is listed, and marks it read
  (acting on it IS reading it). Recipient-scoped like mark_read.
  """
  def mark_handled(delivery_id, user_id, resolution) when is_binary(resolution) do
    with {:ok, d} <- get_delivery(delivery_id, user_id) do
      d
      |> Ecto.Changeset.change(%{
        data: Map.put(d.data || %{}, "handled", resolution),
        read_at: d.read_at || DateTime.utc_now()
      })
      |> Repo.update()
    end
  end

  @doc """
  The people asking to join an event that no host has answered yet, newest
  first: `[%{requester_id, name, at}]`, one per person however many hosts the
  request reached. The name is the account's as it is NOW – somebody asked
  for one before asking reads by it. Somebody since let in another way, or
  not allowed back (`EventBans`), is not asking.

  The desk's row reads this (`Watchers.join_requests/3`): a request reached
  the hosts only as an Alert on home, and the event itself never showed it
  (walk, Journey 67).
  """
  def pending_join_requests(build_id) when is_integer(build_id) do
    rows =
      from(d in Autogenesis.Notifications.Delivery,
        where: d.build_id == ^build_id and d.topic == "join_request",
        where: fragment("(?->>'handled') IS NULL", d.data),
        order_by: [desc: d.inserted_at],
        select: {d.data, d.inserted_at}
      )
      |> Repo.all()
      |> Enum.flat_map(fn {data, at} ->
        case Integer.parse(to_string((data || %{})["requester_id"] || "")) do
          {id, ""} -> [{id, at}]
          _ -> []
        end
      end)
      |> Enum.uniq_by(&elem(&1, 0))

    ids = Enum.map(rows, &elem(&1, 0))

    users =
      if ids == [],
        do: %{},
        else: from(u in Autogenesis.Accounts.User, where: u.id in ^ids) |> Repo.all() |> Map.new(&{&1.id, &1})

    for {id, at} <- rows,
        %Autogenesis.Accounts.User{} = u <- [users[id]],
        not Autogenesis.EventBans.banned?(build_id, id),
        not Autogenesis.Sandbox.collaborator?(build_id, id),
        do: %{requester_id: id, name: Autogenesis.Accounts.User.signature_name(u), at: at}
  rescue
    _ -> []
  end

  def pending_join_requests(_), do: []

  @doc """
  Settle every copy of one person's waiting join request on an event, whoever
  it was delivered to. A request reaches the owner AND the co-hosts, so the
  first host to answer answers it for all of them – the others' alerts stop
  offering Approve on something already decided. A ban settles them the same
  way, as declined.
  """
  def settle_join_requests(build_id, requester_id, resolution)
      when is_integer(build_id) and is_integer(requester_id) and is_binary(resolution) do
    import Ecto.Query

    requester = to_string(requester_id)

    from(d in Autogenesis.Notifications.Delivery,
      where: d.build_id == ^build_id and d.topic == "join_request",
      where: fragment("(?->>'requester_id') = ?", d.data, ^requester),
      where: fragment("(?->>'handled') IS NULL", d.data)
    )
    |> Repo.all()
    |> Enum.each(fn d ->
      d
      |> Ecto.Changeset.change(%{
        data: Map.put(d.data || %{}, "handled", resolution),
        read_at: d.read_at || DateTime.utc_now()
      })
      |> Repo.update()
    end)

    :ok
  rescue
    _ -> :ok
  end

  def settle_join_requests(_, _, _), do: :ok

  @doc """
  Delete notification delivery rows for this user. Used when a user clears a
  grouped row from the Notifications screen.
  """
  def delete_deliveries(user_id, ids) when is_integer(user_id) and is_list(ids) do
    import Ecto.Query

    ids =
      ids
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()

    {deleted, _} =
      from(d in Autogenesis.Notifications.Delivery,
        where: d.user_id == ^user_id and d.id in ^ids
      )
      |> Repo.delete_all()

    {:ok, deleted}
  end
  
  @doc """
  Mark all of a user's notifications read.
  Returns {n_updated, nil} per Ecto's update_all semantics.
  """
  def mark_all_read(user_id) do
    import Ecto.Query
  
    now = DateTime.utc_now()
  
    {n_updated, _} =
      from(d in Autogenesis.Notifications.Delivery,
        where: d.user_id == ^user_id and is_nil(d.read_at)
      )
      |> Repo.update_all(set: [read_at: now])
  
    {:ok, n_updated}
  end

  # (The channel choice lives in `channels_for/2` beside `deliver/2`.)
  defp channel_atom("in_app"), do: :in_app
  defp channel_atom("email"), do: :email
  defp channel_atom("push"), do: :push
  defp channel_atom(_), do: nil

  # Sanitize a caller-supplied channel list for STORAGE (string form). in_app is
  # always present; email and push are opt-in.
  defp normalize_channels(list) when is_list(list) do
    extra =
      list
      |> Enum.map(&to_string/1)
      |> Enum.filter(&(&1 in ["email", "push"]))

    Enum.uniq(["in_app" | extra])
  end

  defp normalize_channels(_), do: ["in_app"]

  # Per-recipient daily cap on the email channel: an app can request "email" on
  # a notify to a member, which sends to their ACCOUNT email (no participant
  # unsubscribe), so bound the blast radius against a busy/looping app.
  @notification_email_cap_per_day 100
  defp email_cap_per_day, do: @notification_email_cap_per_day

  defp dispatch(:in_app, _rule, event) do
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "user_notifications_#{event.user_id}",
      {:notification_delivered, event}
    )
  end

  # EMAIL — render + send via the existing Swoosh mailer. Best-effort: a mail
  # failure must never break the in-app delivery that already happened.
  defp dispatch(:email, rule, event) do
    try do
      user = Autogenesis.Accounts.get_user!(event.user_id)
      category = Map.get(event, :category) || "app_activity"

      cond do
        not (is_binary(user.email) and user.email != "") ->
          :ok

        Autogenesis.Accounts.notification_channel_muted?(user, category, "email") ->
          :ok

        # A FALLBACK email stands in for a push the person cannot receive, so
        # it is held per event per hour (see `@fallback_emails_per_hour`).
        Map.get(event, :email_fallback) == true and
            not Autogenesis.SpamGuard.allow?(
              {:fallback_email, event.user_id, Map.get(event, :build_id) || 0},
              [{@fallback_emails_per_hour, 3600}]
            ) ->
          :ok

        not Autogenesis.SpamGuard.allow?(
          {:notification_email, event.user_id},
          [{@notification_email_cap_per_day, 86_400}]
        ) ->
          Logger.info("notification email capped for user #{event.user_id}")

        true ->
          # VISUAL-PLAN §2: an alert ABOUT AN EVENT is signed by the event, not
          # by Mimi. The event's name is what a person recognises in a full
          # inbox — "Mimi: 3 days to go" tells them which product sent it, not
          # which of their plans it is about. Alerts with no event behind them
          # (there are none today, but the column is nullable) keep the old
          # wording rather than pretending to a name they do not have.
          event_name = event_title(Map.get(event, :build_id))
          # A sender that names the subject (a Blast, a change of plan) gives
          # account holders the same subject as everybody else on the event.
          subject =
            Map.get(rule, :email_subject) ||
              email_subject(Map.get(rule, :display_text), event_name, Map.get(event, :message))

          unsubscribe_url =
            AutogenesisWeb.Endpoint.url() <>
              "/eu/" <> Autogenesis.Accounts.email_unsubscribe_token(user, category)

          # REACH: the mailer's answer was being dropped on the floor, so an
          # address that hard-fails every time looked exactly like one that
          # works — and the manager kept chasing down it. A failure here is
          # recorded ON THE USER (cleared when they change the address), and
          # it never affects this delivery: the other channels have already
          # gone out and there is nothing to undo.
          case Autogenesis.Accounts.UserNotifier.deliver_notification(
                 user.email,
                 subject,
                 Map.get(event, :message) || "You have a new alert.",
                 unsubscribe_url,
                 [header_image: Autogenesis.ShareCard.email_image_url(Map.get(event, :build_id))] ++
                   account_email_opts(event.user_id, Map.get(event, :build_id), Map.get(event, :rule_id), Map.get(event, :message)) ++
                   [from_mimi: Autogenesis.Attribution.from_mimi?(Map.get(event, :data))]
               ) do
            {:error, reason} ->
              Logger.warning("notification email rejected for user #{event.user_id}: #{inspect(reason)}")
              Autogenesis.Reach.note_email_failure(event.user_id, inspect(reason))

            _ ->
              :ok
          end
      end
    rescue
      e -> Logger.warning("notification email failed: #{inspect(e)}")
    end

    :ok
  end

  # The event's name for a subject line, or nil. Best-effort by construction: a
  # missing or deleted build simply means the alert keeps its generic wording,
  # and a lookup is never worth failing a delivery over.
  defp event_title(build_id) when is_integer(build_id) do
    Autogenesis.Sandbox.get_build(build_id) |> event_name()
  rescue
    _ -> nil
  end

  defp event_title(_), do: nil

  @doc false
  # UX-AUDIT-2 H2: what an account email about an event needs to say what it
  # is — the event (its button), why it came (a rule they wrote, their own
  # event, or one they are on), and, for a guest, where Reply goes
  # (`EmailReplies`, which already reads `u<id>` for accounts). A host is not
  # given a Reply-To into their own desk.
  def account_email_opts(user_id, build_id, rule_id, body \\ nil)

  def account_email_opts(user_id, build_id, rule_id, body) when is_integer(build_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = build ->
        host? = Autogenesis.GuestPrivacy.host?(build, user_id)

        why =
          cond do
            is_integer(rule_id) -> :alert
            host? -> :host
            true -> :guest
          end

        reply = if host?, do: nil, else: Autogenesis.EmailReplies.reply_to(build, to_string(user_id))

        # The chat no longer emails: what is new there rides this email
        # (ChatDelivery.chat_line/2), for anyone without the app.
        # A Blast of a chat line is not news about itself (`except_body`).
        chat = if is_integer(user_id), do: Autogenesis.ChatDelivery.chat_line(build.id, to_string(user_id), except_body: body)
        [build: build, why: why, reply_to: reply, chat_line: chat]

      _ ->
        [why: if(is_integer(rule_id), do: :alert, else: nil)]
    end
  rescue
    _ -> []
  end

  def account_email_opts(_user_id, _build_id, rule_id, _body), do: [why: if(is_integer(rule_id), do: :alert, else: nil)]

  # PUSH — hand off to the push scaffold. No-ops (logs) until FCM is configured.
  defp dispatch(:push, rule, event) do
    if push_channel_allowed?(event) do
      hold? = push_held?(event)

      %{"title" => title, "body" => body} =
        push_face(
          Map.get(rule, :display_text),
          Map.get(event, :message) || "You have a new alert.",
          event_title(Map.get(event, :build_id))
        )

      if hold? do
        Autogenesis.Workers.HeldPush.hold(Autogenesis.Accounts.get_user!(event.user_id), title, body,
          data: push_route(event),
          link: push_link(Map.get(event, :build_id)),
          image: Map.get(event, :image),
          category: Map.get(event, :category) || "app_activity"
        )
      else
        Autogenesis.Push.notify(event.user_id, title, body,
          data: push_route(event),
          link: push_link(Map.get(event, :build_id)),
          image: Map.get(event, :image)
        )
      end
    end

    :ok
  end

  @doc false
  # UX-AUDIT-2 H1 — WHAT A TAP NEEDS TO KNOW. Every delivered alert pushed the
  # literal kind "notification" and a build id, so the app could not tell a
  # "blast a reminder?" nudge from a countdown, and had no prefill to open the
  # composer with. The delivery row already holds all of it and the bell
  # already routes from it, so the push carries the ROW'S id (the app loads
  # it and routes exactly as the bell does – a push and its bell row cannot
  # open different places) plus the real kind, for a device that cannot load
  # the row before it has to show something.
  def push_route(event) do
    data = Map.get(event, :data) || %{}
    kind = if is_map(data), do: data["kind"] || data[:kind], else: nil

    %{
      "kind" => to_string(kind || "notification"),
      "build_id" => to_string(Map.get(event, :build_id) || ""),
      "delivery_id" => to_string(Map.get(event, :delivery_id) || "")
    }
    # Mimi's words keep saying so on the way to the device: a web push of
    # them wears her star (`Attribution.from_mimi?/1`).
    |> then(fn route -> if Autogenesis.Attribution.from_mimi?(data), do: Map.put(route, "written_by", "mimi"), else: route end)
  end

  @doc """
  PLAY-IT-THROUGH-PLAN §3.3 — WHAT A PUSH SAYS, as one pure function, so the
  push that goes out and the replay that shows it cannot word it differently.

  THE TITLE SAYS WHICH PLAN, THE BODY SAYS WHAT. Most senders pass the message
  as `display_text` too (every `notify_all` fan-out does), which put one
  sentence on a lock screen twice. A distinct display text is the title;
  otherwise the event's name is, as HostNotify already does, and "Mimi" when
  there is no event. UX-AUDIT-4 H2: no web address on a lock screen – the tap
  target (`push_link/1`, `push_route/1`) already opens the event.
  """
  def push_face(display_text, body, event_name) do
    title =
      case display_text do
        s when is_binary(s) and s != "" and s != body -> s
        _ -> event_name || "Mimi"
      end

    %{"title" => push_text(title), "body" => push_text(body)}
  end

  @doc """
  PLAY-IT-THROUGH-PLAN §3.3 — the subject line of an alert email, shared by
  the sender and the replay for the same reason as `push_face/3`.

  VISUAL-PLAN §2: an alert ABOUT AN EVENT is signed by the event, not by Mimi.
  The event's name is what a person recognises in a full inbox. Alerts with no
  event behind them keep the old wording rather than pretending to a name.
  """
  def email_subject(display_text, event_name, message \\ nil)

  # THE PUSH'S TITLE IS NOT A SUBJECT (walk, Journey 14). A host notice is
  # titled with the event's name and a Blast with its own body, so a host's
  # inbox filled with "Friendsgiving: Friendsgiving" and a guest's subject was
  # the whole message, line break and all. Then the subject is the event's
  # name and the sentence's first words.
  def email_subject(display_text, event_name, message)
      when is_binary(event_name) and event_name != "" and is_binary(message) and message != "" and
             (display_text == event_name or display_text == message) do
    case subject_words(message) do
      "" -> "#{event_name} – an update"
      words -> "#{event_name} – #{words}"
    end
  end

  def email_subject(display_text, event_name, _message) do
    case {display_text, event_name} do
      {s, nil} when is_binary(s) and s != "" -> "Mimi: #{s}"
      # One shape for every subject an event sends: "So long, Ines – …" (an
      # account and a link guest got ":" and "–" for one Blast, WALK-LOG
      # Journey 39, Found broken 10).
      # And the first words, never the whole message: a race-day email's
      # subject ran "…: Mimi, for Dana Whitfield: 🎉 On your marks – …
      # United States of America · Bib pickup…" (WALK-LOG Journey 38). The
      # "Mimi, for <host>:" signature belongs to the body, not the subject.
      {s, name} when is_binary(s) and s != "" -> "#{name} – #{subject_words(String.replace(s, ~r/^Mimi, for [^:]{1,60}:\s*/u, ""))}"
      {_, nil} -> "Mimi alert"
      {_, name} -> "#{name} – an update"
    end
  end

  # The first line of a message, cut at a word near 70 characters.
  defp subject_words(message) do
    line = message |> String.split(~r/\R/u, parts: 2) |> hd() |> String.trim()

    if String.length(line) <= 70 do
      line
    else
      cut = line |> String.slice(0, 70) |> String.replace(~r/\s+\S*$/u, "")
      cut <> "…"
    end
  end

  @doc "The event's name as a push title or subject signs it (cut at 60), or nil."
  def event_name(%{title: t}) when is_binary(t) and t != "", do: String.slice(t, 0, 60)
  def event_name(_), do: nil

  @push_url ~r{(?:https?://|www\.)[^\s<>"]+}iu

  @doc """
  UX-AUDIT-4 H2 — NO PUSH CARRIES A WEB ADDRESS (owner, Sep 19 2026: "we
  shouldnt have a web address in any push – that looks extremely odd").

  The guard every push leaving this module passes through: any `http(s)://`
  or `www.` address is taken out of the text and the gap tidied, so a sender
  that splices a link into a sentence cannot put it on a lock screen. A
  sentence that needs its link has it elsewhere – the push's TAP opens the
  event (`push_link/1`, `push_route/1`) and the email renders a button.
  Stripped rather than refused: the rest of the sentence is still the news.
  A stripped push is logged, so the sender that tried can be found and fixed
  at its source. Pure apart from that log line.
  """
  def push_text(text) when is_binary(text) do
    if Regex.match?(@push_url, text) do
      Logger.warning("push text carried a web address; stripped before sending")

      text
      |> String.replace(@push_url, "")
      |> String.replace(~r/[ \t]{2,}/, " ")
      |> String.replace(~r/\s+([.,!?;:])/u, "\\1")
      # A label left with nothing after it ("this updates it:", "Link –").
      |> String.replace(~r/\s*[:–-]\s*$/u, "")
      |> String.replace(~r/\s*[:–-]\s*([.!?])/u, "\\1")
      |> String.trim()
      |> case do
        "" -> "Open the event to see more."
        t -> t
      end
    else
      text
    end
  end

  def push_text(other), do: other

  # The event's address, for a tap on the WEB notification (FCM opens it).
  defp push_link(build_id) when is_integer(build_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = b ->
        case Autogenesis.Addresses.url_for(b) do
          u when is_binary(u) and u != "" -> u
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  defp push_link(_), do: nil

  # UX-AUDIT-2 M1: muted means no push; quiet hours means LATER
  # (`push_held?/1`), which is a different answer and used to be the same one.
  defp push_channel_allowed?(event) do
    category = Map.get(event, :category) || "app_activity"
    user = Autogenesis.Accounts.get_user!(event.user_id)

    not Autogenesis.Accounts.notification_channel_muted?(user, category, "push")
  rescue
    _ -> true
  end

  defp push_held?(event) do
    event.user_id |> Autogenesis.Accounts.get_user!() |> quiet_hours_now?()
  rescue
    _ -> false
  end

  # ====================================================================
  # LLM PROMPT TRANSLATION (the "notifications menu" feature)
  # ====================================================================
  # The user types a natural-language alert request against an existing build,
  # e.g. "let me know when humidity drops below 40%". We send the prompt + the
  # build's AST context (so the LLM knows what topics the build already uses)
  # to Gemini with a structured tool-call schema. The tool returns the fields
  # needed to make a Rule. We then call find_or_create_rule with those.

  @doc """
  Translate a free-text notification request into a Rule. Returns
  `{:ok, rule, :created | :existing}` or `{:error, reason_string}`.

  `build` is the Autogenesis.Sandbox.Build whose AST we use as context.
  `user_id` is the owner of the rule.
  `prompt` is the user's natural-language request.
  """
  def translate_prompt_to_rule(build, user_id, prompt, opts \\ [])
      when is_binary(prompt) and is_list(opts) do
    case llm_translate(build, prompt, opts) do
      {:ok, parsed} ->
        parsed =
          if parsed["topic"] == "user_activity" do
            normalize_user_activity_target(parsed, build)
          else
            parsed
          end
  
        cond do
          # EVENTS PIVOT: activity alerts work on EVERY rung. They used to be
          # refused on link/public ("the audience is anonymous"), but `link`
          # is now every event's default rung and a guest who acts is a named
          # participant. The one thing that can't work is naming someone who
          # isn't on the roster yet — say so, and offer the aggregate version
          # (a trigger on anyone) instead of a dead end.
          parsed["topic"] == "user_activity" and unknown_person(parsed, build) != nil ->
            __check_user_filter_for_test__(parsed, build)
  
          true ->
            case verify_or_infer_params(build, parsed["topic"], parsed["target_state_key"], parsed["params"]) do
              {:ok, final_params} ->
                clauses = parsed["trigger_clauses"] || []
                combinator = parsed["trigger_combinator"] || "and"
  
                with :ok <- Trigger.validate_clauses(clauses),
                    :ok <- Trigger.validate_action_ids(clauses, build) do
                  final_params =
                    if parsed["topic"] == "event" do
                      # Both injected server-side: the build this rule is being
                      # written on, and the person writing it. `viewer_id` is
                      # the gate EventFacts checks, so it must never be
                      # anything the client or the model can name.
                      final_params
                      |> Map.put("build_id", build.id)
                      |> Map.put("viewer_id", user_id)
                    else
                      final_params
                    end

                  final_params =
                    if parsed["topic"] == "user_activity" do
                      base = Map.put(final_params, "build_id", build.id)

                      # On SHARED apps (members beyond the owner) "someone"
                      # means another member, so exclude the creator's own
                      # actions. On SOLO apps the owner is the only actor, so
                      # excluding them would mean the monitor never fires —
                      # keep their actions in scope.
                      if Autogenesis.Visibility.shared?(build) do
                        Map.put_new(base, "exclude_user_id", user_id)
                      else
                        base
                      end
                    else
                      final_params
                    end
  
                  # User-chosen cadence/channels take precedence over parsed.
                  interval =
                    Keyword.get(opts, :poll_interval_minutes) ||
                      parsed["poll_interval_minutes"] || 5

                  channels =
                    opts |> Keyword.get(:channels, ["in_app"]) |> normalize_channels()

                  # Ground the (optional) EFFECT against this app's real
                  # vocabulary — same resolution as in-app automations. A
                  # miss returns the router's friendly "this app tracks: …"
                  # message instead of a silently-dead effect.
                  case ground_rule_effect(build, parsed) do
                    {:ok, on_fire} ->
                      # "Drops 10% from NOW" → snapshot the current value and
                      # compile an absolute clause (see compile_baseline/2).
                      case compile_baseline(parsed, final_params) do
                        {:ok, clauses, baseline} ->
                          attrs = %{
                            "user_id" => user_id,
                            "build_id" => build.id,
                            "topic" => parsed["topic"],
                            "params" => final_params,
                            "trigger_clauses" => clauses,
                            "trigger_combinator" => combinator,
                            "target_state_key" => parsed["target_state_key"] || "live_data",
                            "poll_interval_minutes" => interval,
                            "channels" => channels,
                            "on_fire_actions" => on_fire,
                            "baseline" => baseline,
                            "source_prompt" => String.slice(prompt, 0, 500),
                            "display_text" =>
                              baseline_display(
                                parsed["display_text"] || "Alert when conditions are met",
                                baseline
                              ),
                            "message_template" => parsed["message_template"] || "Alert fired"
                          }

                          find_or_create_rule(attrs)
                          |> refresh_on_fire(on_fire)
                          |> refresh_baseline(clauses, baseline)
                          |> revive_if_paused()

                        {:error, msg} ->
                          {:error, msg}
                      end

                    {:error, msg} ->
                      {:error, msg}
                  end
                else
                  {:error, reason} -> {:error, reason}
                end
  
              {:error, :not_in_app} ->
                {:error, not_available_msg()}
            end
        end
  
      {:error, :not_in_app} ->
        {:error, not_available_msg()}

      {:error, :needs_app_change} ->
        {:error, evolve_app_msg()}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp do_schedule_one_off(user_id, message, minutes, channels) do
    minutes = minutes |> min(525_600) |> max(1)
    fire_at = DateTime.utc_now() |> DateTime.add(minutes * 60, :second)

    job =
      Autogenesis.Workers.GlobalNotificationWorker.new(
        %{
          "user_id" => user_id,
          "message" => message,
          "channels" => channels,
          # Persisted so the "refresh" action can re-arm with the same delay.
          "delay_minutes" => minutes
        },
        scheduled_at: fire_at
      )

    case Oban.insert(job) do
      {:ok, job} ->
        summary = "#{message} – in #{humanize_delay(minutes)}"

        {:ok,
         %{
           "id" => job.id,
           "kind" => "once",
           "status" => "created",
           "summary" => summary
         }}

      {:error, _changeset} ->
        {:error, "Could not schedule that reminder."}
    end
  end

  defp humanize_delay(minutes) when minutes >= 1440 do
    days = div(minutes, 1440)
    "#{days} #{if days == 1, do: "day", else: "days"}"
  end

  defp humanize_delay(minutes) when minutes >= 60 do
    hours = div(minutes, 60)
    "#{hours} #{if hours == 1, do: "hour", else: "hours"}"
  end

  defp humanize_delay(minutes), do: "#{minutes} #{if minutes == 1, do: "minute", else: "minutes"}"

  # ==========================================================================
  # QUIET HOURS — the do-not-disturb window for PUSH.
  #
  # Stored under notification_prefs["quiet_hours"]:
  #     %{"enabled" => bool, "start" => "22:00", "end" => "07:00",
  #       "utc_offset_minutes" => -300}
  #
  # The offset is captured from the CLIENT at save time (no tz database is
  # loaded server-side), so the window is evaluated against the user's real
  # wall clock; across a DST flip it's off by an hour until the sheet is
  # next saved — a documented tradeoff, not a bug to "fix" into tzdata.
  # PUSH ONLY by design: in-app deliveries still land silently (the feed and
  # badge are not a disturbance), and email doesn't buzz anyone at 3am.
  # ==========================================================================

  @doc "Is the user's quiet-hours window active right now?"
  def quiet_hours_now?(%{notification_prefs: prefs}) when is_map(prefs),
    do: quiet_hours_now?(Map.get(prefs, "quiet_hours"), DateTime.utc_now())

  def quiet_hours_now?(_), do: false

  @doc false
  def quiet_hours_now?(%{"enabled" => true, "start" => s, "end" => e} = qh, %DateTime{} = now)
      when is_binary(s) and is_binary(e) do
    with {:ok, start_min} <- parse_hhmm(s),
         {:ok, end_min} <- parse_hhmm(e),
         true <- start_min != end_min do
      offset =
        case qh["utc_offset_minutes"] do
          n when is_integer(n) and n >= -840 and n <= 840 -> n
          _ -> 0
        end

      local = Integer.mod(now.hour * 60 + now.minute + offset, 1440)

      if start_min < end_min,
        do: local >= start_min and local < end_min,
        else: local >= start_min or local < end_min
    else
      _ -> false
    end
  end

  def quiet_hours_now?(_, _), do: false

  @doc """
  UX-AUDIT-2 M1: when this person's quiet hours END, as a UTC instant — the
  moment a held push goes out. `now` itself when no window is active (so a
  push held by a race goes at once).
  """
  def quiet_hours_end(%{notification_prefs: %{"quiet_hours" => %{"end" => e} = qh}}, %DateTime{} = now)
      when is_binary(e) do
    # The window is judged at `now`, the instant asked about – not the wall
    # clock (UX-AUDIT-11 L1: the test failed whenever it ran outside 22–07).
    with true <- quiet_hours_now?(qh, now),
         {:ok, end_min} <- parse_hhmm(e) do
      offset =
        case qh["utc_offset_minutes"] do
          n when is_integer(n) and n >= -840 and n <= 840 -> n
          _ -> 0
        end

      local = Integer.mod(now.hour * 60 + now.minute + offset, 1440)
      wait = Integer.mod(end_min - local, 1440)
      now |> DateTime.add(wait * 60 - now.second, :second) |> DateTime.truncate(:second)
    else
      _ -> now
    end
  end

  def quiet_hours_end(_user, now), do: now

  defp parse_hhmm(<<h1, h2, ?:, m1, m2>>)
       when h1 in ?0..?2 and h2 in ?0..?9 and m1 in ?0..?5 and m2 in ?0..?9 do
    hours = (h1 - ?0) * 10 + (h2 - ?0)
    minutes = (m1 - ?0) * 10 + (m2 - ?0)
    if hours <= 23, do: {:ok, hours * 60 + minutes}, else: :error
  end

  defp parse_hhmm(_), do: :error

  def translate_global_prompt_to_rule(user_id, prompt, _tz_offset \\ 0, opts \\ [])
      when is_integer(user_id) and is_binary(prompt) and is_list(opts) do
    case global_llm_translate(prompt, opts) do
      # ONE-OFF at a relative time ("in an hour…"). Scheduled as an Oban job,
      # not a rule — nothing to watch, just a timer.
      {:ok, %{"fire_in_minutes" => fire_in} = parsed}
      when is_integer(fire_in) and fire_in > 0 ->
        message = parsed["message_template"] || parsed["display_text"] || "Reminder"
        channels = opts |> Keyword.get(:channels, ["in_app"]) |> normalize_channels()
        do_schedule_one_off(user_id, message, fire_in, channels)

      {:ok, parsed} ->
        clauses = parsed["trigger_clauses"] || []
        combinator = parsed["trigger_combinator"] || "and"
        topic = parsed["topic"]
        target = parsed["target_state_key"] || topic || "live_data"

        # User-chosen cadence/channels take precedence over the parsed defaults.
        interval =
          Keyword.get(opts, :poll_interval_minutes) ||
            parsed["poll_interval_minutes"] || 5

        channels = opts |> Keyword.get(:channels, ["in_app"]) |> normalize_channels()

        with :ok <- Trigger.validate_clauses(clauses),
             # "Drops 10% from NOW" → snapshot current value, compile an
             # absolute clause. Non-baseline rules pass through untouched.
             {:ok, clauses, baseline} <- compile_baseline(parsed, parsed["params"] || %{}) do
          attrs = %{
            "user_id" => user_id,
            "build_id" => nil,
            "topic" => topic,
            "params" => parsed["params"] || %{},
            "trigger_clauses" => clauses,
            "trigger_combinator" => combinator,
            "target_state_key" => target,
            "poll_interval_minutes" => interval,
            "channels" => channels,
            "on_fire_actions" => [],
            "baseline" => baseline,
            "source_prompt" => String.slice(prompt, 0, 500),
            "display_text" =>
              baseline_display(
                parsed["display_text"] || "Alert when conditions are met",
                baseline
              ),
            "message_template" => parsed["message_template"] || "Alert fired"
          }

          case find_or_create_rule(attrs)
               |> refresh_on_fire([])
               |> refresh_baseline(clauses, baseline)
               |> revive_if_paused() do
            {:ok, rule, status} ->
              {:ok,
               %{
                 "kind" => "monitor",
                 "status" => to_string(status),
                 "rule_id" => rule.id,
                 "summary" => rule.display_text || "Alert when conditions are met"
               }}

            {:error, _} ->
              {:error, "Could not create that alert."}
          end
        else
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp global_llm_translate(prompt, opts) do
    system = """
    You translate a user's standalone notification request into a structured alert.
    This alert is NOT attached to a mini app. It can watch external topics only.

    Allowed topics:
      - weather: params should include lat, lon, and optional name when the place is known.
      - markets: params should include symbol, or symbols for a watchlist.
        symbol must be the TICKER ("BTC", "AAPL", "EUR/USD") — never a company
        or coin NAME. bitcoin → "BTC", apple → "AAPL", ether → "ETH".
      - sports: params should include league and optional home/away teams.
      - news: params can include query, category, or location.
      - tv: params can include country, or mode "web".
      - feed: new posts from anything that publishes RSS/Atom — params must
        include url: a site/blog, a YouTube channel URL
        ("https://www.youtube.com/@handle"), a subreddit ("r/name"), a GitHub
        repo, or a direct feed URL. Fires on new posts/videos/episodes.
      - web_extract: params must include url and fields.
      - platform_stats: params can be empty.

    Use trigger_clauses with these operators: eq, neq, lt, lte, gt, gte, in, contains, changed.
    For "tell me when it changes" requests, use:
      [{"op": "changed", "left": "$state.<target_state_key>"}]

    COMPARISONS — how thresholds anchor. Pick ONE:
      - Explicit threshold ("below $50k", "over 90 degrees") → normal trigger_clauses.
      - Change over the data's own window ("drops 10% today / in a day") →
        clause on the topic's change field (e.g. $state.markets.change_pct).
      - Relative to RIGHT NOW ("drops 10% from now", "falls 5% from here", or a
        bare "drops 10%" with NO window) → set compare_to "baseline" with
        baseline_pct, baseline_direction ("drop"/"rise"), and baseline_field
        (the numeric field to track: markets → "price", weather →
        "temperature_raw"). OMIT trigger_clauses — the server snapshots the
        current value and arms the exact threshold.

    Set target_state_key to the topic name unless a clearer state key is needed.
    Set display_text to a short static label. Set message_template to the alert text shown when fired.

    ONE-OFFS: if the request happens ONCE at a relative time ("in an hour…",
    "in 20 minutes…"), set fire_in_minutes to the delay and OMIT topic and
    trigger_clauses.
    If required params are unknowable, set error with a brief user-facing message.
    """

    user_message = "#{delivery_pref_block(opts)}USER REQUEST:\n#{prompt}"

    tool = %{
      name: "configure_notification",
      description: "Emit the parsed notification rule fields.",
      input_schema: %{
        type: "object",
        properties: %{
          topic: %{
            type: "string",
            enum: ["weather", "sports", "markets", "news", "tv", "feed", "web_extract", "platform_stats"]
          },
          params: %{type: "object"},
          target_state_key: %{type: "string"},
          poll_interval_minutes: %{type: "integer"},
          trigger_clauses: %{
            type: "array",
            items: %{
              type: "object",
              properties: %{
                op: %{type: "string", enum: ["eq", "neq", "lt", "lte", "gt", "gte", "in", "contains", "changed"]},
                left: %{type: "string"},
                right: %{}
              }
            }
          },
          trigger_combinator: %{type: "string", enum: ["and", "or"]},
          compare_to: %{
            type: "string",
            enum: ["absolute", "window", "baseline"],
            description:
              "How the threshold anchors. 'baseline' = relative to the value AT CREATION TIME ('drops 10% from now'). With baseline, OMIT trigger_clauses."
          },
          baseline_pct: %{
            type: "number",
            description: "For compare_to baseline: the percent change that fires (10 for 10%)."
          },
          baseline_direction: %{type: "string", enum: ["drop", "rise"]},
          baseline_field: %{
            type: "string",
            description:
              "For compare_to baseline: the numeric field to track (markets: 'price', weather: 'temperature_raw')."
          },
          fire_in_minutes: %{
            type: "integer",
            description: "For ONE-OFF requests at a relative time ('in an hour', 'in 20 minutes'): the delay in minutes. Omit topic/clauses for pure one-offs."
          },
          display_text: %{type: "string"},
          message_template: %{type: "string"},
          error: %{type: "string"}
        }
      }
    }

    case Autogenesis.AI.tool_call(system, user_message, tool) do
      {:ok, parsed, usage} when is_map(parsed) ->
        Autogenesis.NotificationRequest.add_usage_tokens(usage.input_tokens, usage.output_tokens)
        translator_decision_from_args(parsed)

      {:error, _reason} ->
        {:error, "Hmm, I couldn't set that one up. Try describing it a little differently."}
    end
  end

  # Interpret a translator tool-input map (from AI.tool_call) into a decision,
  # shared by both translators. `needs_app_change` (per-app only) means the
  # request needs a capability this app lacks → evolve. An `error` becomes a
  # friendly decline; a topic with no filter falls back to fire-on-any-change.
  defp translator_decision_from_args(args) when is_map(args) do
    cond do
      args["needs_app_change"] == true ->
        {:error, :needs_app_change}

      is_binary(args["error"]) and args["error"] != "" ->
        {:error, args["error"]}

      # One-offs need no topic/clauses — a timer, optionally with a page effect.
      is_integer(args["fire_in_minutes"]) and args["fire_in_minutes"] > 0 ->
        {:ok, args}

      is_binary(args["topic"]) and args["topic"] != "" ->
        cond do
          is_list(args["trigger_clauses"]) and args["trigger_clauses"] != [] -> {:ok, args}
          # Baseline rules ship no clauses — the server compiles them from a
          # creation-time snapshot (compile_baseline/2).
          args["compare_to"] == "baseline" and is_number(args["baseline_pct"]) -> {:ok, args}
          is_list(args["action_ids"]) and args["action_ids"] != [] -> {:ok, args}
          is_binary(args["user_filter"]) and args["user_filter"] != "" -> {:ok, args}
          is_map(args["payload_filter"]) -> {:ok, args}
          true ->
            {:ok,
             Map.put(args, "trigger_clauses", [
               %{"op" => "changed", "left" => "$state.#{args["target_state_key"] || "live_data"}"}
             ])}
        end

      true ->
        {:error, "Hmm, I couldn't set that one up. Try describing it a little differently."}
    end
  end

  defp translator_decision_from_args(_),
    do: {:error, "Hmm, I couldn't set that one up. Try describing it a little differently."}

  # ====================================================================
  # RULE EFFECTS — ground the translator's effect fields into real
  # on_fire_actions, via AutomationRouter's shared effect vocabulary.
  # (@rule_effects is defined at the top of the module — see note there.)
  # ====================================================================

  defp ground_rule_effect(build, parsed) do
    effect = parsed["effect"]

    if effect in @rule_effects do
      spec = %{
        "effect" => effect,
        "target" => parsed["effect_target"],
        "value" => parsed["effect_value"],
        "amount" => parsed["effect_amount"],
        "action_ref" => parsed["effect_target"],
        "action_args" => parsed["effect_value"]
      }

      case Jason.decode(build.raw_code || "{}") do
        {:ok, ast} when is_map(ast) ->
          case Autogenesis.AutomationRouter.build_effect(ast, spec) do
            {:ok, action} -> {:ok, [action]}
            {:error, msg} when is_binary(msg) -> {:error, msg}
            _ -> {:error, "I couldn't wire that change up – try describing what should happen differently."}
          end

        _ ->
          {:error, "That event isn't ready yet, so it can't be changed automatically."}
      end
    else
      {:ok, []}
    end
  end

  # The dedup key ignores on_fire_actions, so re-creating a rule the user
  # previously had as notify-only (or with a different effect) returns
  # :existing — refresh the stored effect so the NEW intent wins.
  defp refresh_on_fire({:ok, rule, :existing} = result, on_fire) do
    if (rule.on_fire_actions || []) != on_fire do
      case rule |> Rule.changeset(%{"on_fire_actions" => on_fire}) |> Repo.update() do
        {:ok, updated} -> {:ok, updated, :existing}
        _ -> result
      end
    else
      result
    end
  end

  defp refresh_on_fire(result, _on_fire), do: result

  # ====================================================================
  # BASELINES — "drops 10% from NOW". The LLM only CLASSIFIES (compare_to
  # "baseline" + pct/direction/field); the server snapshots the current
  # value and compiles an ABSOLUTE clause, so the evaluators need no new
  # ops. After each fire we re-anchor at the fire-time value.
  # ====================================================================

  defp compile_baseline(%{"compare_to" => "baseline"} = parsed, params) do
    pct = parsed["baseline_pct"]
    field = parsed["baseline_field"]
    topic = parsed["topic"]

    cond do
      not (is_number(pct) and pct > 0) or not is_binary(field) or field == "" ->
        {:error, "I couldn't work out the percentage to watch for – try \"drops 10% from now\"."}

      not is_binary(topic) or topic == "" ->
        {:error, "I couldn't work out what data to watch – try naming it, like \"bitcoin\" or \"AAPL\"."}

      true ->
        # A baseline rule we can't ground is a lie — refuse rather than arm
        # a threshold anchored to nothing.
        case Autogenesis.DataResolver.fetch(topic, params || %{}) do
          {:ok, value} ->
            case baseline_number(value, field) do
              current when is_number(current) ->
                direction = if parsed["baseline_direction"] == "rise", do: "rise", else: "drop"
                {op, threshold} = baseline_threshold(current, pct, direction)
                target = parsed["target_state_key"] || topic

                clause = %{"op" => op, "left" => "$state.#{target}.#{field}", "right" => threshold}

                baseline = %{
                  "value" => current,
                  "pct" => pct * 1.0,
                  "direction" => direction,
                  "field" => field,
                  "at" => DateTime.utc_now() |> DateTime.to_iso8601()
                }

                {:ok, [clause], baseline}

              _ ->
                {:error,
                 "I couldn't read the current value to anchor your \"from now\" – try again in a moment."}
            end

          {:error, _} ->
            {:error, "I couldn't fetch that data right now to set your baseline – try again in a moment."}
        end
    end
  end

  defp compile_baseline(parsed, _params), do: {:ok, parsed["trigger_clauses"] || [], nil}

  defp baseline_threshold(current, pct, "rise"),
    do: {"gte", Float.round(current * (1 + pct / 100), 6)}

  defp baseline_threshold(current, pct, _drop),
    do: {"lte", Float.round(current * (1 - pct / 100), 6)}

  # Deep numeric read ("price" or "prices.btc") against the fetched data.
  # Values often arrive display-formatted ("$61,204.55") — strip and parse.
  defp baseline_number(value, field) when is_map(value),
    do: value |> baseline_get(String.split(field, ".")) |> baseline_num()

  defp baseline_number(value, _field), do: baseline_num(value)

  defp baseline_get(data, []), do: data
  defp baseline_get(data, [k | rest]) when is_map(data), do: baseline_get(Map.get(data, k), rest)
  defp baseline_get(_, _), do: nil

  defp baseline_num(n) when is_number(n), do: n

  defp baseline_num(s) when is_binary(s) do
    case Float.parse(String.replace(s, ~r/[^0-9.\-]/, "")) do
      {n, _} -> n
      _ -> nil
    end
  end

  defp baseline_num(_), do: nil

  # "When BTC drops 10% (from 61204, fires below 55084)" — the user sees
  # exactly what got armed. Stripped + re-appended on every re-anchor.
  defp baseline_display(label, nil), do: label

  defp baseline_display(label, %{"value" => v, "direction" => dir, "pct" => pct})
       when is_number(v) and is_number(pct) do
    threshold = if dir == "rise", do: v * (1 + pct / 100), else: v * (1 - pct / 100)
    word = if dir == "rise", do: "above", else: "below"
    "#{label} (from #{baseline_fmt(v)}, fires #{word} #{baseline_fmt(threshold)})"
  end

  defp baseline_display(label, _), do: label

  defp baseline_fmt(n) when is_number(n) do
    n = n * 1.0

    if n == Float.round(n),
      do: n |> round() |> Integer.to_string(),
      else: :erlang.float_to_binary(Float.round(n, 2), decimals: 2)
  end

  defp rebase_display(text, baseline) when is_binary(text) do
    text
    |> String.replace(~r/ \(from .*\)$/, "")
    |> baseline_display(baseline)
  end

  defp rebase_display(text, _baseline), do: text

  # Re-asking the same baseline sentence dedups to the ONE existing rule
  # (dedup hashes the baseline's identity, not its moving threshold) — but
  # the intent is "from NOW", so refresh the snapshot + armed clause.
  defp refresh_baseline({:ok, rule, :existing} = result, clauses, %{} = baseline) do
    case rule
         |> Rule.changeset(%{
           "trigger_clauses" => clauses,
           "baseline" => baseline,
           "display_text" => rebase_display(rule.display_text, baseline)
         })
         |> Repo.update() do
      {:ok, updated} ->
        RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})
        {:ok, updated, :existing}

      _ ->
        result
    end
  end

  defp refresh_baseline(result, _clauses, _baseline), do: result

  @doc """
  After a baseline rule fires, re-anchor at the fire-time value so it only
  fires again after ANOTHER full move — a price hovering at the threshold
  must not spam. No-op for non-baseline rules. Called by RuleEvaluator and
  the sweeper (not by manual "Run now" — a test must not move the anchor).
  """
  def rebaseline_after_fire(%Rule{baseline: %{"pct" => pct} = b} = rule, value)
      when is_number(pct) do
    field = b["field"] || ""
    current = baseline_number(value, field)

    if is_number(current) do
      direction = b["direction"] || "drop"
      {op, threshold} = baseline_threshold(current, pct, direction)

      left =
        case rule.trigger_clauses do
          [%{"left" => l} | _] when is_binary(l) -> l
          _ -> "$state.#{rule.target_state_key || rule.topic}.#{field}"
        end

      new_baseline =
        b
        |> Map.put("value", current)
        |> Map.put("at", DateTime.utc_now() |> DateTime.to_iso8601())

      case rule
           |> Rule.changeset(%{
             "trigger_clauses" => [%{"op" => op, "left" => left, "right" => threshold}],
             "baseline" => new_baseline,
             "display_text" => rebase_display(rule.display_text, new_baseline)
           })
           |> Repo.update() do
        {:ok, updated} ->
          Autogenesis.AutomationLog.record("rebaseline", %{
            rule_id: rule.id,
            build_id: rule.build_id,
            user_id: rule.user_id,
            detail: %{"field" => field, "value" => current, "threshold" => threshold}
          })

          RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})
          :ok

        _ ->
          :ok
      end
    else
      :ok
    end
  rescue
    _ -> :ok
  end

  # The legacy sweeper passes a plain select-map, not a %Rule{} — reload the
  # real rule (only when a baseline is actually present) and re-dispatch.
  def rebaseline_after_fire(%{id: id, baseline: %{"pct" => _}} = sub, value)
      when is_integer(id) and not is_struct(sub) do
    case Repo.get(Rule, id) do
      %Rule{} = rule -> rebaseline_after_fire(rule, value)
      _ -> :ok
    end
  end

  def rebaseline_after_fire(_rule, _value), do: :ok

  # ====================================================================
  # EVOLVE RE-VALIDATION — when a build (usually the user's page) evolves,
  # rules referencing renamed/removed things get repaired (jaro, silent)
  # or paused (with a notification + one-tap fix). Never silently dropped,
  # never left firing into the void.
  # ====================================================================

  @effect_state_types ~w(update_state toggle_boolean increment_number decrement_number clear_state array_clear)
  @effect_coll_types ~w(collection_clear collection_delete)

  @doc """
  Called after an evolution persists. Best-effort: never raises into the
  evolve pipeline.
  """
  def revalidate_rules_for_build(build_id) when is_integer(build_id) do
    with %{raw_code: raw} = build when is_binary(raw) <- Autogenesis.Sandbox.get_build(build_id),
         {:ok, ast} when is_map(ast) <- Jason.decode(raw) do
      state_keys =
        (Map.keys(reval_map(ast["state"])) ++ Map.keys(reval_map(ast["derived_keys"])))
        |> Enum.map(&to_string/1)
        |> Enum.uniq()

      action_ids = ast["actions"] |> reval_map() |> Map.keys() |> Enum.map(&to_string/1)
      collections = collections_in_ast(ast)

      from(r in Rule, where: r.build_id == ^build_id)
      |> Repo.all()
      |> Enum.each(&revalidate_rule(&1, build, state_keys, collections, action_ids))

      :ok
    else
      _ -> :ok
    end
  rescue
    e ->
      Logger.error("revalidate_rules_for_build(#{build_id}) crashed: #{Exception.message(e)}")
      :ok
  end

  defp reval_map(m) when is_map(m), do: m
  defp reval_map(_), do: %{}

  # Collections are declared implicitly by the actions that use them.
  defp collections_in_ast(ast) do
    ast["actions"]
    |> reval_map()
    |> Map.values()
    |> Enum.flat_map(&collect_collection_refs/1)
    |> Enum.uniq()
  end

  defp collect_collection_refs(%{} = m) do
    here =
      case m["collection"] do
        c when is_binary(c) and c != "" -> [c]
        _ -> []
      end

    nested =
      m
      |> Map.values()
      |> Enum.flat_map(fn
        v when is_map(v) ->
          collect_collection_refs(v)

        v when is_list(v) ->
          Enum.flat_map(v, fn
            i when is_map(i) -> collect_collection_refs(i)
            _ -> []
          end)

        _ ->
          []
      end)

    here ++ nested
  end

  defp collect_collection_refs(_), do: []

  defp revalidate_rule(rule, build, state_keys, collections, action_ids) do
    {fixed_effects, effect_missing} =
      repair_effect_actions(rule.on_fire_actions || [], state_keys, collections, action_ids)

    {fixed_clauses, clause_missing} =
      repair_clause_action_ids(rule.trigger_clauses || [], action_ids)

    missing = Enum.uniq(effect_missing ++ clause_missing)

    cond do
      missing != [] ->
        pause_rule_for_evolution(rule, build, missing)

      fixed_effects != (rule.on_fire_actions || []) or
          fixed_clauses != (rule.trigger_clauses || []) ->
        case rule
             |> Rule.changeset(%{
               "on_fire_actions" => fixed_effects,
               "trigger_clauses" => fixed_clauses
             })
             |> Repo.update() do
          {:ok, updated} ->
            Autogenesis.AutomationLog.record("rule_repaired", %{
              rule_id: rule.id,
              build_id: rule.build_id,
              user_id: rule.user_id,
              detail: %{"display_text" => rule.display_text}
            })

            RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})

          # A dedup collision (the repaired form already exists as another
          # rule) or validation failure: leave the rule as-is; the next
          # evolve pass will look again.
          _ ->
            :ok
        end

      true ->
        :ok
    end
  end

  defp repair_effect_actions(actions, state_keys, collections, action_ids) do
    Enum.map_reduce(actions, [], fn action, miss ->
      case repair_effect_action(action, state_keys, collections, action_ids) do
        {:ok, a} -> {a, miss}
        {:missing, name, a} -> {a, [name | miss]}
      end
    end)
  end

  defp repair_effect_action(%{"type" => t, "target" => target} = a, keys, _colls, _actions)
       when t in @effect_state_types do
    case repair_ref(target, keys) do
      {:ok, fixed} -> {:ok, Map.put(a, "target", fixed)}
      :missing -> {:missing, to_string(target), a}
    end
  end

  defp repair_effect_action(%{"type" => t, "collection" => c} = a, _keys, colls, _actions)
       when t in @effect_coll_types do
    case repair_ref(c, colls) do
      {:ok, fixed} -> {:ok, Map.put(a, "collection", fixed)}
      :missing -> {:missing, to_string(c), a}
    end
  end

  # run_action effects are inlined COPIES (sequences) — recurse into steps.
  defp repair_effect_action(%{"type" => "sequence", "steps" => steps} = a, keys, colls, actions)
       when is_list(steps) do
    {fixed_steps, missing} =
      Enum.map_reduce(steps, [], fn step, miss ->
        case repair_effect_action(step, keys, colls, actions) do
          {:ok, s} -> {s, miss}
          {:missing, name, s} -> {s, [name | miss]}
        end
      end)

    case missing do
      [] -> {:ok, Map.put(a, "steps", fixed_steps)}
      [name | _] -> {:missing, name, a}
    end
  end

  defp repair_effect_action(a, _keys, _colls, _actions), do: {:ok, a}

  # Exact, else jaro ≥ 0.82 (same bar as action-id repair at creation) —
  # evolutions usually RENAME, and renames stay close.
  defp repair_ref(name, valid) do
    name = to_string(name)

    if name in valid do
      {:ok, name}
    else
      case nearest_action_id(name, valid) do
        {match, score} when score >= 0.82 -> {:ok, match}
        _ -> :missing
      end
    end
  end

  # user_activity clauses pin real action ids ("…latest_event.action_id").
  defp repair_clause_action_ids(clauses, action_ids) do
    Enum.map_reduce(clauses, [], fn
      %{"left" => left, "right" => right} = c, miss ->
        if is_binary(left) and String.ends_with?(left, ".action_id") do
          case repair_clause_right(right, action_ids) do
            {:ok, fixed} -> {Map.put(c, "right", fixed), miss}
            {:missing, names} -> {c, names ++ miss}
          end
        else
          {c, miss}
        end

      c, miss ->
        {c, miss}
    end)
  end

  defp repair_clause_right(right, action_ids) when is_binary(right) do
    case repair_ref(right, action_ids) do
      {:ok, fixed} -> {:ok, fixed}
      :missing -> {:missing, [right]}
    end
  end

  defp repair_clause_right(right, action_ids) when is_list(right) do
    results =
      Enum.map(right, fn
        r when is_binary(r) -> {r, repair_ref(r, action_ids)}
        r -> {r, {:ok, r}}
      end)

    missing = for {r, :missing} <- results, do: to_string(r)

    if missing == [] do
      {:ok, Enum.map(results, fn {_r, {:ok, fixed}} -> fixed end)}
    else
      {:missing, missing}
    end
  end

  defp repair_clause_right(right, _action_ids), do: {:ok, right}

  # No confident repair → pause with a reason + one in-app notification.
  # Never delete (user's work), never keep firing a broken effect (haunted
  # page), never silently convert to notify-only (changed meaning).
  defp pause_rule_for_evolution(rule, build, missing) do
    _ = build
    lost = missing |> Enum.take(3) |> Enum.map(&"\"#{&1}\"") |> Enum.join(", ")
    reason = "This event changed and no longer has #{lost}."

    case rule
         |> Ecto.Changeset.change(enabled: false, paused_reason: String.slice(reason, 0, 490))
         |> Repo.update() do
      {:ok, updated} ->
        Autogenesis.AutomationLog.record("rule_paused", %{
          rule_id: rule.id,
          build_id: rule.build_id,
          user_id: rule.user_id,
          ok: false,
          detail: %{"missing" => missing, "display_text" => rule.display_text}
        })

        RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})

        label = rule.display_text || "your alert"

        deliver(
          %{id: rule.id, user_id: rule.user_id, build_id: rule.build_id, channels: ["in_app"]},
          %{
            rule_id: rule.id,
            user_id: rule.user_id,
            build_id: rule.build_id,
            topic: "system",
            message: "Paused \"#{label}\" – #{reason} Open Alerts to fix it in one tap.",
            data: %{"source" => "rule_paused"}
          }
        )

      _ ->
        :ok
    end
  rescue
    e ->
      Logger.error("pause_rule_for_evolution failed for rule #{rule.id}: #{Exception.message(e)}")
      :ok
  end

  # A rule the SYSTEM paused comes back to life when the user re-creates it
  # via NL — that re-grounding IS the fix. User-paused rules (enabled=false,
  # no paused_reason) stay paused; find_or_create_rule never revives either.
  defp revive_if_paused({:ok, %Rule{paused_reason: reason, enabled: false} = rule, :existing})
       when is_binary(reason) and reason != "" do
    case rule
         |> Ecto.Changeset.change(enabled: true, paused_reason: nil)
         |> Repo.update() do
      {:ok, updated} ->
        if Providers.managed?(updated.topic, updated.params || %{}) do
          RuleEvaluator.ensure_started(updated.topic, updated.params || %{})
          RuleEvaluator.notify_rules_changed(updated.topic, updated.params || %{})
        end

        {:ok, updated, :existing}

      _ ->
        {:ok, rule, :existing}
    end
  end

  # Enabled but still flagged (shouldn't normally happen) — clear the flag.
  defp revive_if_paused({:ok, %Rule{paused_reason: reason} = rule, status})
       when is_binary(reason) and reason != "" do
    case rule |> Ecto.Changeset.change(paused_reason: nil) |> Repo.update() do
      {:ok, updated} -> {:ok, updated, status}
      _ -> {:ok, rule, status}
    end
  end

  defp revive_if_paused(result), do: result

  # Used when the request is for EXTERNAL/world data this app doesn't fetch
  # (weather, prices, sports, a web page, ...). Global notifications can watch
  # that data, so point the user there. We never auto-change the app.
  defp not_available_msg do
    "This isn't something this event keeps track of, so Mimi can't watch for it here."
  end

  # Used when the request depends on something APP-SPECIFIC the app doesn't have
  # yet (an event/action/data only this app could produce). Text-only; we never
  # auto-evolve. Public so the automation router shares the exact wording for
  # in-app automations (conditions/scheduled/etc.) — same message to the user.
  # It says what is missing and stops: it used to send the host to a "✨ Improve
  # button" that no longer exists (stress pass, Sep 30 2026), and ONE DOOR
  # (AskDoors) rules out sending them anywhere.
  def evolve_app_msg do
    "Mimi can't watch for that – it's not something this event keeps track of yet."
  end

  defp verify_or_infer_params(build, topic, target_key, provided_params) do
    # SPECIAL CASE: user_activity is a server-side concept, not an AST topic.
    # Sharable / public builds always have user_activity data available,
    # whether or not the AST declares a fetch_data action for it. Skip the
    # AST scan and accept the LLM's params (build_id will be injected by
    # the caller).
    # RUNNING-PLAN §2: `event` joins user_activity as a server-side topic. It
    # is not an AST fetch and never will be — the facts belong to the platform,
    # not to the page — so scanning the tree for it would refuse every rule a
    # host writes about their own event.
    if topic in ["user_activity", "event"] do
      {:ok, provided_params || %{}}
    else
      do_verify_or_infer_params(build, topic, target_key, provided_params)
    end
  end

  defp do_verify_or_infer_params(build, topic, target_key, provided_params) do
    case Jason.decode(build.raw_code || "{}") do
      {:ok, ast} ->
        fetch_actions = collect_fetch_actions(Map.get(ast, "actions", %{}))

        match =
          Enum.find(fetch_actions, fn f -> f.topic == topic and f.target == target_key end) ||
            Enum.find(fetch_actions, fn f -> f.topic == topic end)

        if match do
          if provided_params != nil and provided_params != %{} do
            {:ok, provided_params}
          else
            {:ok, match.params || %{}}
          end
        else
          {:error, :not_in_app}
        end

      _ ->
        if provided_params != nil and provided_params != %{} do
          {:ok, provided_params}
        else
          {:error, :not_in_app}
        end
    end
  end

  # ---- LLM PROMPT TRANSLATION INTERNALS ----

  # Renders the user's explicit delivery/cadence choices (made in the UI before
  # submitting) as context the translator must honor. Returns "" when none were
  # passed, so a bare prompt behaves exactly as before.
  defp delivery_pref_block(opts) do
    channels = Keyword.get(opts, :channels)
    interval = Keyword.get(opts, :poll_interval_minutes)

    lines =
      []
      |> maybe_pref_line(channels && "Deliver via: #{describe_channels(channels)}")
      |> maybe_pref_line(
        interval && "Desired check frequency: #{humanize_interval(interval)}"
      )

    case lines do
      [] ->
        ""

      ls ->
        """

        USER DELIVERY PREFERENCES (the user explicitly chose these in the UI — honor them):
        #{Enum.map_join(ls, "\n", &"  - #{&1}")}
        Set poll_interval_minutes to match the desired check frequency above when one is given.
        """
    end
  end

  defp maybe_pref_line(lines, nil), do: lines
  defp maybe_pref_line(lines, false), do: lines
  defp maybe_pref_line(lines, line), do: lines ++ [line]

  defp describe_channels(channels) when is_list(channels) do
    channels
    |> normalize_channels()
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

  defp llm_translate(build, prompt, opts \\ []) do
  
    system = """
    You translate user notification requests into structured rules.
    The user is configuring an alert against a running event page. Extract:
    
      - topic: one of "event", "weather", "sports", "markets", "news", "tv", "feed", "web_extract", "web_scrape", "user_activity"

        PREFER "event" whenever the question is about THIS EVENT ITSELF — how many
        people are coming, who hasn't answered, what's still unclaimed, spots left,
        the waitlist, how close the date is, whether the outcome is met. Those facts
        belong to the platform, so "event" needs no fetch_data action in the app and
        must be chosen even when the page has no matching fetch. Its fields, all flat
        numbers or booleans, addressed as $state.event.<field>:

          going · maybe · no · responded · not_responded · headcount · capacity ·
          spots_left · waiting · pending · rsvp_open · days_to_go · round ·
          open_claims · claimed_items · asks_owing · transport_need ·
          transport_seats · transport_short · rain_chance · high_temp · low_temp ·
          outcome_pct · outcome_met · announced_pending · cancelled ·
          hours_to_start · hours_to_end · hours_to_day · hours_since_end ·
          hours_since_day · local_day

        and four LISTS, compared only with "has": answered_names · going_names ·
        open_item_names · claimed_item_names

        Use "event".rain_chance / high_temp / low_temp for the weather AT THIS EVENT
        (the venue, on the day) rather than the "weather" topic, which needs the page
        to fetch a forecast of its own. A field can be nil when it is not knowable
        yet — a forecast more than a week out is nil, not zero.

      - params: copy EXACT params from the existing fetch_data action in EXISTING APP CONTEXT.
        For event: leave empty — the server injects build_id and viewer_id.
        For user_activity: leave empty — server injects build_id and exclude_user_id.
        user_activity works on every event, whoever can open it. A user_filter must be one of
        the EXACT names in the roster block below (members by username, guests by the name
        they gave); "when anyone …" means no user_filter.
      - target_state_key: for user_activity ALWAYS "live_activity"; for event ALWAYS
        "event". For other topics, match the existing app's fetch_data target.
      - poll_interval_minutes: 5 default. 60 for slow-moving things. 1 for user_activity.
        For event: 15 — the facts change when somebody acts, not on a clock.
    
    For the TRIGGER, choose ONE pattern:
    
      PATTERN A — Structured filters (PREFERRED for user_activity):
        Set `action_ids` (list of strings), `user_filter` (string, optional),
        `payload_filter` (object {key, value}, optional). The server composes
        these into the trigger clauses. Do NOT set trigger_clauses yourself.
    
      PATTERN B — Explicit clauses (for numeric/threshold rules, e.g. weather):
        Set `trigger_clauses` as a list of clause objects directly:
        
          {"op": "lt", "left": "$state.<target>.<field>", "right": <number>}
        
        Operators:
          eq, neq   — equality (works for strings/numbers/booleans)
          lt, lte, gt, gte — numeric comparison
          in        — value is in a list (right must be a list)
          contains  — string contains (substring match)
          changed   — value changed since last check (no right operand needed)
          has       — a LIST contains a value (event name and item lists)
        
        Combine with `trigger_combinator`: "and" (default) or "or".
    
      PATTERN C — Fire on any change:
        Set `trigger_clauses` to:
          [{"op": "changed", "left": "$state.<target>"}]

      PATTERN D — Baseline, relative to RIGHT NOW ("drops 10% from now",
        "falls 5% from here", or a bare "drops 10%" with NO window):
        Set compare_to "baseline" + baseline_pct + baseline_direction
        ("drop"/"rise") + baseline_field (the numeric field under the target,
        e.g. "price_raw"). OMIT trigger_clauses — the server snapshots the
        current value and arms the exact threshold. An explicit window
        ("drops 10% today") is NOT a baseline — use the topic's change field
        in trigger_clauses instead.
    
    ====================================================================
    CLAUSE EXAMPLES
    ====================================================================
    
    "Alert me when humidity drops below 40":
      topic: "weather"
      trigger_clauses: [
        {"op": "lt", "left": "$state.weather.humidity_raw", "right": 40}
      ]
      trigger_combinator: "and"
    
    "Alert me when price goes above 200 OR below 100":
      trigger_clauses: [
        {"op": "gt", "left": "$state.markets.price_raw", "right": 200},
        {"op": "lt", "left": "$state.markets.price_raw", "right": 100}
      ]
      trigger_combinator: "or"
    
    "Alert me when someone adds an item" (user_activity):
      topic: "user_activity"
      target_state_key: "live_activity"
      action_ids: ["add_item", "quick_add"]
      message_template: "${username} added an item"
    
    "Alert me when sarah adds an item":
      topic: "user_activity"
      target_state_key: "live_activity"
      action_ids: ["add_item", "quick_add"]
      user_filter: "sarah"
      message_template: "${username} added an item"
    
    "Alert me when an item gets marked done":
      topic: "user_activity"
      target_state_key: "live_activity"
      action_ids: ["set_status"]
      payload_filter: {"key": "new_status", "value": "done"}
      message_template: "${username} marked an item done"
    
    ====================================================================
    ACTION_ID MATCHING
    ====================================================================
    Action IDs are the KEYS of the `actions` map in EXISTING APP CONTEXT.
    Use ONLY action_ids that exist. The server validates and rejects unknown
    references.
    
    When the user describes intent generically, include all semantically
    matching actions:
      "adds" → all create-style actions: add_item, quick_add, create_X, new_X
      "removes/deletes" → all destroy-style actions
      "marks done/complete" → set_status with payload_filter on the relevant field
    
    When the user is SPECIFIC ("alert me when sarah marks Bread done"), use
    only the matching action_ids and add appropriate payload_filter clauses.
    
    ====================================================================
    USERNAME MATCHING
    ====================================================================
    The COLLABORATORS section lists EXACT usernames. Only filter on those
    strings  case-sensitive. If the user mentions a name not in the list,
    set `error` with a friendly message listing available usernames.
    
    ====================================================================
    EFFECT — the rule can also DO something in the app when it fires
    ====================================================================
    If the user wants the app to CHANGE when the condition fires ("set my mood
    to sad", "bump the counter", "run the reset"), set:
      - effect: "set_value" | "increment" | "decrement" | "toggle" | "clear" |
                "run_action"  (omit or "notify_only" for a plain alert)
      - effect_target: the state value to change, or the action to run, in the
        app's own words (the server resolves it against EXISTING APP CONTEXT
        and rejects anything that doesn't exist — never invent names)
      - effect_value: for set_value, the value to write (e.g. "sad");
        for run_action, optional fixed arguments
      - effect_amount: for increment/decrement (default 1)
    The user STILL gets the in-app alert as a receipt; the effect is additive.
    Only set an effect the user asked for — never invent side effects.

    For an EVENT, one more effect exists, and only these two things:
      - effect: "event_action" with effect_target one of
          "rsvp_close"  — stop taking answers ("close RSVPs at 30")
          "rsvp_open"   — start taking them again
    Use it ONLY when the host asked for the event itself to change, not just to
    be told. It cannot do anything else: it can never send a message, post,
    announce, admit somebody, move the date or edit the details, because a
    threshold typed once is not a host approving words to their guests. If they
    ask for one of those, set no effect and let the alert tell them, so they do
    it themselves.

    When you set an event action, SAY SO in display_text — "Close RSVPs when 30
    people say yes", not "Alert when conditions are met". It is the only place
    the host reads back what they just handed over.

    ====================================================================
    MESSAGE TEMPLATE
    ====================================================================
    Set `message_template` to short alert text shown when the rule fires.
    Use ${field} placeholders. For user_activity:
    
      ${username}         who did it
      ${action_id}        which action
      ${payload.X}        any payload field (e.g. ${payload.name})
    
    Set `display_text` to a STATIC label for the rules list (no placeholders).
    
    ====================================================================
    USER_ACTIVITY DATA SHAPE
    ====================================================================
    Under $state.live_activity:
      event_count
      latest_event_id
      latest_event.username
      latest_event.user_id
      latest_event.action_id
      latest_event.inserted_at
      latest_event.payload.<field>
    
    ====================================================================
    DECIDING WHAT'S POSSIBLE  (read carefully — get this right)
    ====================================================================
    Work through these IN ORDER. Only move to the next step if the current one
    doesn't apply.

    1. CAN THIS APP ALREADY DO IT? Look at EXISTING APP CONTEXT. If the request
       matches an existing action (user_activity on a real action_id) OR data the
       app already fetches (an existing fetch_data topic), then MAP IT NORMALLY.
       Do NOT decline something the app can already do. When in doubt about
       whether an existing action/topic covers the request, prefer mapping it.
       This includes counts/thresholds on $state.live_activity (e.g. event_count)
       and on any already-fetched topic's fields.

    2. IS IT EXTERNAL/WORLD DATA? Weather, sports, stock or crypto prices, news,
       TV, or the contents of a public web page are world data. Set the matching
       `topic` (weather/sports/markets/web_scrape) EVEN IF this app doesn't
       currently fetch it — the server handles routing it elsewhere. Do NOT set
       `needs_app_change` for world data; it is not app-specific.

    3. IS IT APP-SPECIFIC BUT MISSING? If the request depends on data, screens,
       events, or actions that would only ever exist INSIDE this app, and the app
       does NOT currently have them (no matching action, not in app state), then
       it can't be watched here or globally — the app itself would have to change.
       Set `needs_app_change` to true. (Example: "tell me when someone comments"
       in an app that has no comment action.) Leave `error` unset in this case.

    4. OTHERWISE UNMAPPABLE: if the request is unclear, references unknown
       entities (e.g. a username not in COLLABORATORS), or needs params that can't
       be known, set `error` with a short, friendly, non-technical reason.

    Never invent action_ids or usernames. Never set both `needs_app_change` and a
    topic — needs_app_change means there is nothing valid to map.
    """
  
    user_message = """
    EXISTING APP CONTEXT (for matching topic/target_state_key conventions):
    #{summarize_build_for_translator(build)}

    COLLABORATORS:
    #{build_collaborator_context(build)}
  #{delivery_pref_block(opts)}
    USER REQUEST:
    #{prompt}
    """
  
    # The shape below is only a CARRIER for the system text, the user text and
    # the tool schema, which are unpacked and sent through tool_call/4 on the
    # platform model. It named a Gemini model and a temperature that were never
    # sent anywhere; both went (AI-DOOR-PLAN) so nobody reads this as a lane.
    payload = %{
  messages: [
    %{role: "system", content: system},
    %{role: "user", content: user_message}
  ],
  tools: [
    %{
      type: "function",
      function: %{
        name: "configure_notification",
        description: "Emit the parsed notification rule fields.",
        parameters: %{
          type: "object",
          properties: %{
            topic: %{
              type: "string",
              # EVENT-ALERTS-PLAN §2.4 defect 2: "event" was missing, so a model
              # honouring the schema could not pick the topic the prompt above
              # tells it to PREFER.
              enum: ["event", "weather", "sports", "markets", "news", "tv", "feed", "web_extract", "web_scrape", "user_activity"],
              description: "The topic of the alert."
            },
            params: %{type: "object"},
            target_state_key: %{type: "string"},
            poll_interval_minutes: %{type: "integer"},
        
            # PATTERN A  structured filters (user_activity)
            action_ids: %{
              type: "array",
              items: %{type: "string"},
              description: "List of action_ids that match the user's intent. For user_activity only."
            },
            user_filter: %{
              type: "string",
              description: "Optional. Specific collaborator username to filter by."
            },
            payload_filter: %{
              type: "object",
              properties: %{
                key: %{type: "string"},
                value: %{type: "string"}
              },
              description: "Optional. Filter user_activity events by a key=value payload match."
            },
        
            # PATTERN B  explicit clauses
            trigger_clauses: %{
              type: "array",
              items: %{
                type: "object",
                properties: %{
                  op: %{
                    type: "string",
                    enum: ["eq", "neq", "lt", "lte", "gt", "gte", "in", "contains", "changed", "has"]
                  },
                  left: %{type: "string"},
                  right: %{}
                }
              },
              description: "Explicit clause list for non-user_activity rules. Each clause has op, left (state path), right (literal or list for 'in')."
            },
            trigger_combinator: %{
              type: "string",
              enum: ["and", "or"],
              description: "How to combine clauses. Default 'and'."
            },

            # PATTERN D — baseline ("drops 10% from now")
            compare_to: %{
              type: "string",
              enum: ["absolute", "window", "baseline"],
              description:
                "How thresholds anchor. 'baseline' = relative to the value AT CREATION TIME. With baseline, OMIT trigger_clauses."
            },
            baseline_pct: %{
              type: "number",
              description: "For compare_to baseline: percent change that fires (10 for 10%)."
            },
            baseline_direction: %{type: "string", enum: ["drop", "rise"]},
            baseline_field: %{
              type: "string",
              description: "For compare_to baseline: the numeric field to track under the target (e.g. 'price_raw')."
            },

            # Effect — what the rule DOES in the app when it fires (optional)
            effect: %{
              type: "string",
              enum: [
                "notify_only",
                "set_value",
                "increment",
                "decrement",
                "toggle",
                "clear",
                "run_action",
                "event_action"
              ],
              description:
                "What to change in the event when the rule fires. Omit or notify_only for a " <>
                  "plain alert. event_action is the platform's own doors and takes only " <>
                  "rsvp_close or rsvp_open as the target."
            },
            effect_target: %{
              type: "string",
              description: "The state value to change (or action to run), in the event's own words."
            },
            effect_value: %{
              description: "For set_value: the value to write. For run_action: optional fixed arguments."
            },
            effect_amount: %{
              type: "integer",
              description: "For increment/decrement. Default 1."
            },

            # Messaging
            display_text: %{
              type: "string",
              description: "A short, user-friendly summary describing when this alert fires AND what it does, e.g., 'When Bitcoin drops 10%, set mood to sad'."
            },
            message_template: %{
              type: "string",
              description: "Alert text shown when fired. Supports ${field} placeholders."
            },
        
            # Control
            needs_app_change: %{
              type: "boolean",
              description: "TRUE only when the request depends on app-specific data, events, or actions this app does not currently have (so it can't be watched here OR from global notifications, and the app would need to be evolved). Do NOT set this for world/external data like weather, prices, sports, news, or web pages – set the matching topic instead. Do NOT set this for anything the app can already do."
            },
            error: %{
              type: "string",
              description: "User-friendly, non-technical reason the request can't be mapped (unclear request, unknown username, unknowable params). Leave unset when needs_app_change is true."
            }
          }
        }
      }
    }
  ],
  tool_choice: %{type: "function", function: %{name: "configure_notification"}}
}
  
    # Pull system/user/tool out of the carrier above and run it through
    # tool_call/4 (the platform model).
    %{messages: msgs, tools: [%{function: fun} | _]} = payload

    sys = Enum.find_value(msgs, "", fn %{role: r, content: c} -> if r == "system", do: c end)
    usr = Enum.find_value(msgs, "", fn %{role: r, content: c} -> if r == "user", do: c end)
    tool = %{name: fun.name, description: fun.description, input_schema: fun.parameters}

    case Autogenesis.AI.tool_call(sys, usr, tool) do
      {:ok, parsed, usage} when is_map(parsed) ->
        Autogenesis.NotificationRequest.add_usage_tokens(usage.input_tokens, usage.output_tokens)
        translator_decision_from_args(parsed)

      {:error, _reason} ->
        {:error, "Hmm, I couldn't set that one up. Try describing it a little differently."}
    end
  end
  defp summarize_build_for_translator(build) do
    case Jason.decode(build.raw_code || "{}") do
      {:ok, ast} ->
        state_keys = Map.keys(Map.get(ast, "state", %{})) |> Enum.join(", ")
        fetch_actions = collect_fetch_actions(Map.get(ast, "actions", %{}))
        action_lines = describe_actions(Map.get(ast, "actions", %{}))

        """
        Title: #{build.title || "Untitled"}
        Prompt that generated this app: #{build.prompt || "(unknown)"}
        Visibility: #{build.visibility || "private"}
        Existing state keys: #{state_keys}
        fetch_data actions in this app: #{inspect(fetch_actions)}

        Actions in this app — for `action_ids`, choose ONLY from these EXACT ids
        (match the user's intent to the closest; do NOT invent new names):
        #{action_lines}
        """
  
      _ ->
        """
        Title: #{build.title || "Untitled"}
        Visibility: #{build.visibility || "private"}
        """
    end
  end

  # One line per action id with a humanized label and its type, so the LLM can
  # map intent ("adds a medication") to the real id ("add_med") instead of
  # guessing from the user's words.
  defp describe_actions(actions) when is_map(actions) and map_size(actions) > 0 do
    actions
    |> Enum.map(fn {id, def} ->
      label = id |> to_string() |> String.replace("_", " ")
      type = if is_map(def), do: def["type"] || "action", else: "action"
      "  - #{id}  (#{label}; #{type})"
    end)
    |> Enum.sort()
    |> Enum.join("\n")
  end

  defp describe_actions(_), do: "  (this event declares no actions)"

  defp collect_fetch_actions(actions) when is_map(actions) do
    actions
    |> Enum.flat_map(fn {_id, action} -> walk_for_fetch(action) end)
  end

  defp build_collaborator_context(build) do
    case roster_names(build) do
      [] ->
        "Nobody named is on this event's roster yet, so a per-person filter can't match anyone. " <>
          "Translate \"when <name> …\" requests WITHOUT a user_filter only if the user clearly " <>
          "means anyone; otherwise keep the user_filter and the server will explain."

      names ->
        "People on this event (use these EXACT spellings for user_filter – members by username, " <>
          "guests by the name they gave):\n" <>
          Enum.map_join(names, "\n", &"  - \"#{&1}\"")
    end
  end

  # EVENTS PIVOT: the roster a per-person activity filter can match —
  # collaborators with usernames PLUS named participants (guests who joined
  # from the link). Same field the provider fills for both.
  defp roster_names(build) do
    members =
      build.id
      |> Autogenesis.Sandbox.list_collaborator_users()
      |> Enum.map(& &1.username)

    guests =
      build.id
      |> Autogenesis.Participants.list_joined()
      |> Enum.map(&Map.get(&1, :name))

    (members ++ guests)
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.map(&String.trim/1)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  @doc false
  def __roster_names_for_test__(build), do: roster_names(build)

  @doc false
  def __check_user_filter_for_test__(parsed, build) do
    case unknown_person(parsed, build) do
      nil ->
        :ok

      who ->
        {:error,
         "I don't see \"#{who}\" on the guest list yet – they'll show up once they've " <>
           "joined from the link. Ask again then, or say \"when anyone …\" to get this for everyone."}
    end
  end

  # The person a user_filter names when nobody on the roster matches it
  # (case-insensitive); nil when it matches or there is no filter.
  defp unknown_person(parsed, build) do
    case parsed["user_filter"] do
      f when is_binary(f) and f != "" ->
        want = f |> String.trim() |> String.downcase()

        if Enum.any?(roster_names(build), &(String.downcase(&1) == want)),
          do: nil,
          else: String.trim(f)

      _ ->
        nil
    end
  end
  
  # Rewrite a trigger expression to use the canonical user_activity target
  # key, regardless of which key the LLM emitted. This protects against the
  # LLM picking an existing app state field (like "items") which the rule
  # evaluator would then clobber.
   
  defp normalize_user_activity_target(parsed, build) do
    canonical = @user_activity_target_key
    # The LLM sometimes invents an action id from the user's phrasing
    # ("add_medication") when the app's real one is "add_med". Snap each
    # reference to the nearest real action id before we build/validate clauses,
    # so a near-miss self-corrects instead of dead-ending in a red error.
    action_ids = repair_action_ids(parsed["action_ids"] || [], build)
    # Snap "sam" to the roster's "Sam" so the runtime compare (exact) hits.
    user_filter =
      case parsed["user_filter"] do
        f when is_binary(f) and f != "" ->
          want = f |> String.trim() |> String.downcase()
          Enum.find(roster_names(build), f, &(String.downcase(&1) == want))

        other ->
          other
      end
    payload_filter = parsed["payload_filter"]
  
    # Build the clauses list from structured filters. The LLM emitted any
    # of these as separate fields; we compose them into clauses here.
    clauses = build_user_activity_clauses(canonical, action_ids, user_filter, payload_filter)
  
    # If the LLM gave us explicit clauses already (Pattern D in the prompt),
    # use those directly. Otherwise use what we built above.
    clauses =
      case parsed["trigger_clauses"] do
        list when is_list(list) and list != [] -> list
        _ -> clauses
      end
  
    # No clauses + no fallback = use $changed semantics.
    clauses =
      if clauses == [] do
        [%{"op" => "changed", "left" => "$state.#{canonical}"}]
      else
        clauses
      end
  
    combinator = parsed["trigger_combinator"] || "and"
  
    parsed
    |> Map.put("target_state_key", canonical)
    |> Map.put("trigger_clauses", clauses)
    |> Map.put("trigger_combinator", combinator)
  end
  
  # Snap each referenced action id to a real one in the app. Exact matches pass
  # through; a close miss (jaro ≥ 0.82, e.g. "add_medication" → "add_med") is
  # corrected; anything with no near match is kept so validation can surface the
  # friendly "available actions" error as a last resort.
  defp repair_action_ids(action_ids, build) when is_list(action_ids) do
    valid = real_action_ids(build)

    if valid == [] do
      action_ids
    else
      valid_set = MapSet.new(valid)

      action_ids
      |> Enum.map(fn id ->
        id = to_string(id)

        if MapSet.member?(valid_set, id) do
          id
        else
          case nearest_action_id(id, valid) do
            {match, score} when score >= 0.82 -> match
            _ -> id
          end
        end
      end)
      |> Enum.uniq()
    end
  end

  defp repair_action_ids(_, _), do: []

  defp real_action_ids(build) do
    case Jason.decode(build.raw_code || "{}") do
      {:ok, ast} -> ast |> Map.get("actions", %{}) |> Map.keys() |> Enum.map(&to_string/1)
      _ -> []
    end
  end

  defp nearest_action_id(_id, []), do: nil

  defp nearest_action_id(id, valid) do
    valid
    |> Enum.map(fn v -> {v, String.jaro_distance(id, v)} end)
    |> Enum.max_by(fn {_v, score} -> score end)
  end

  # Build a list of clauses from the structured user_activity filter fields.
  # Each clause is a self-contained map; the combinator is AND.
  defp build_user_activity_clauses(target, action_ids, user_filter, payload_filter) do
    []
    |> maybe_add_action_clause(target, action_ids)
    |> maybe_add_user_clause(target, user_filter)
    |> maybe_add_payload_clause(target, payload_filter)
  end
  
  defp maybe_add_action_clause(clauses, _target, []), do: clauses
  
  defp maybe_add_action_clause(clauses, target, [single]) when is_binary(single) do
    clauses ++ [%{
      "op" => "eq",
      "left" => "$state.#{target}.latest_event.action_id",
      "right" => single
    }]
  end
  
  defp maybe_add_action_clause(clauses, target, ids) when is_list(ids) and ids != [] do
    string_ids = Enum.filter(ids, &is_binary/1)
  
    case string_ids do
      [] -> clauses
      [single] -> maybe_add_action_clause(clauses, target, [single])
      multiple ->
        clauses ++ [%{
          "op" => "in",
          "left" => "$state.#{target}.latest_event.action_id",
          "right" => multiple
        }]
    end
  end
  
  defp maybe_add_action_clause(clauses, _target, _ids), do: clauses
  
  defp maybe_add_user_clause(clauses, target, user) when is_binary(user) and user != "" do
    clauses ++ [%{
      "op" => "eq",
      "left" => "$state.#{target}.latest_event.username",
      "right" => user
    }]
  end
  
  defp maybe_add_user_clause(clauses, _target, _user), do: clauses
  
  defp maybe_add_payload_clause(clauses, target, %{"key" => k, "value" => v})
      when is_binary(k) and is_binary(v) and k != "" do
    clauses ++ [%{
      "op" => "eq",
      "left" => "$state.#{target}.latest_event.payload.#{k}",
      "right" => v
    }]
  end
  
  defp maybe_add_payload_clause(clauses, _target, _filter), do: clauses
  
  defp walk_for_fetch(%{"type" => "fetch_data"} = action) do
    [%{topic: action["topic"], target: action["target"], params: action["params"]}]
  end

  defp walk_for_fetch(%{"type" => "sequence", "steps" => steps}) when is_list(steps) do
    Enum.flat_map(steps, &walk_for_fetch/1)
  end

  defp walk_for_fetch(%{"type" => "conditional"} = action) do
    Enum.flat_map(Map.get(action, "on_true", []), &walk_for_fetch/1) ++
      Enum.flat_map(Map.get(action, "on_false", []), &walk_for_fetch/1)
  end

  defp walk_for_fetch(_), do: []
end
