defmodule Autogenesis.TopicValidator do
  # user_activity is a push/subscribe-only collaboration topic; it has no fixed
  # output schema (its shape is app-defined), so it's allowed but not in
  # @topic_fields below.
  # web_extract's fields are app-declared (like user_activity's shape), so it
  # is allowed but has no fixed schema in @topic_fields below.
  # owner_events lists the build owner's other upcoming public events; the
  # identity param is server-injected, so AST-side params are just {}.
  #
  # LIVE-DATA-PLAN §7: this was a THIRD hand-kept copy of the vocabulary. It is
  # now `AI.available_topics/0` — the list intake chooses from and the build
  # model is taught — plus the RETIRED topics below, which nothing teaches any
  # more but which old builds still carry and must still validate through an
  # edit (the showcase build reads platform_stats). A retired topic is
  # accepted, never offered.
  @retired_topics ["platform_stats"]

  # UNIVERSAL FRESHNESS FIELDS — every live topic's payload can carry these
  # (attach_stale_flag / attach_stale_list_flag stamp `stale`; providers
  # stamp `as_of`). They used to be UNBINDABLE for 6 of 7 schema'd topics:
  # the whole staleness UX was plumbed transport-side and then rejected at
  # build time by this allowlist, so apps rendered stale data as if live.
  # Merged into every topic below so `$state.x.stale` / `$state.x.as_of`
  # validate everywhere.
  @freshness_fields ~w(stale as_of)

  # Define the strict API contracts for each topic
  @raw_topic_fields %{
    "weather" =>
      ~w(city temperature feels_like humidity wind_speed wind_direction condition icon is_day temperature_raw feels_like_raw humidity_raw wind_speed_raw wind_direction_raw weather_code forecast timezone timezone_abbreviation utc_offset_seconds),
    "air_quality" =>
      ~w(city aqi aqi_raw standard category us_aqi european_aqi dominant pm2_5 pm2_5_raw pm10 pm10_raw ozone_raw no2_raw so2_raw co_raw uv_index uv_index_raw uv_level pollen_available grass_pollen_raw tree_pollen_raw ragweed_pollen_raw weed_pollen_raw pollen_level),
    "markets" =>
      ~w(symbol name price price_raw change change_pct change_raw change_pct_raw direction currency market_state asset_class error),
    "news" => ~w(headline summary source url published_at category image_url),
    "feed" => ~w(title summary author source url published_at image_url id),
    "tv" =>
      ~w(show episode code season number airtime airstamp runtime network genres show_type language rating rating_raw image summary url),
    "sports" =>
      ~w(league home_team home_score home_logo away_team away_score away_logo status is_live winner game_time venue local_team season rank team badge played win draw loss goals_for goals_against goal_diff points form zone),
    "web_scrape" => ~w(url content content_hash),
    "images" => ~w(url thumbnail photographer source_url width height query kind),
    "geocode" => ~w(lat lon formatted timezone),
    "places" => ~w(name category address lat lon distance),
    "owner_events" => ~w(id title icon url date label),
    # EVENTS — dated-upcoming-list contract (rocket launches, …).
    "events" => ~w(id title starts_at ends_at location status url image_url detail tags),
    # HOLIDAYS — list rows (events convention): soonest-first per country.
    "holidays" => ~w(id date name local_name weekday days_until is_today country nationwide),
    # DICTIONARY — one word, one map; a miss is found:false, never an error.
    "dictionary" =>
      ~w(word found phonetic part_of_speech definition example definitions synonyms antonyms),
    # BOOKS — map with a results list + `first` convenience row. The row
    # fields (title/author/year/pages/isbn/cover_url/subjects/url) live
    # UNDER results/first, so they're reached via $item.* or .first.* and
    # the top-level allowlist stays the envelope keys.
    "books" => ~w(query found count results first),
    # First-party platform metrics (the public "Autogenesis Live" showcase). Not
    # advertised to the build LLM (kept out of ai.ex's @available_topics) — it's
    # for the hand-authored showcase, not general user apps.
    "platform_stats" =>
      ~w(total_apps apps_today apps_week apps_week_delta users users_delta shared_pct tokens success_rate clean_rate avg_build_secs avg_cost daily cost_series builds_series success_daily signups_daily failure_stages updated_at)
  }

  # Every topic gets the freshness fields folded in — no per-topic drift.
  @topic_fields Map.new(@raw_topic_fields, fn {topic, fields} ->
                  {topic, Enum.uniq(fields ++ @freshness_fields)}
                end)

  @doc "The live-data topics the platform serves (for tooling)."
  def allowed_topics, do: Autogenesis.TopicReference.available_topics() ++ @retired_topics

  @doc "Topics old builds may carry that nothing teaches any more."
  def retired_topics, do: @retired_topics

  @doc "Known top-level keys of the topic response, where its shape is closed."
  def known_fields(topic), do: Map.get(@topic_fields, topic)

  def validate(ast) do
    actions = Map.get(ast, "actions", %{})
    # Walk ALL screen roots, not the legacy single "ui" key. Modern apps store
    # their trees under "screens"; reading "ui" here meant the schema-binding
    # check silently did nothing for every multi-screen app.
    roots = Autogenesis.AstRoots.roots(ast)

    topic_actions =
      expand_topic_actions(actions) ++
        expand_trigger_topic_actions(Map.get(ast, "triggers", []))

    #  Check for completely hallucinated topics
    topic_errors = validate_topics(topic_actions)
    # Check for hallucinated UI bindings on valid topics
    schema_errors = validate_ui_bindings(topic_actions, roots, actions)
    # Cap web_extract count — each is a recurring scrape + LLM extraction;
    # an app declaring a dozen quietly becomes a real cost/latency problem.
    extract_errors = validate_web_extract_budget(topic_actions)

    all_errors = topic_errors ++ schema_errors ++ extract_errors

    if all_errors == [], do: :ok, else: {:error, all_errors}
  end

  # Per-build ceiling on distinct web_extract sources. Each polls a scrape
  # (Firecrawl) and re-extracts with an LLM on change — a handful is fine, a
  # dozen is a cost/latency footgun. Counts distinct URLs so N components
  # reading one source don't count N times.
  @max_web_extract_sources 6

  defp validate_web_extract_budget(topic_actions) do
    urls =
      topic_actions
      |> Enum.filter(fn {_id, a} -> a["topic"] == "web_extract" end)
      |> Enum.flat_map(fn {_id, a} ->
        p = a["params"] || %{}
        List.wrap(p["url"]) ++ List.wrap(p["urls"])
      end)
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    if length(urls) > @max_web_extract_sources do
      [
        "This app uses #{length(urls)} separate web_extract sources; the limit is #{@max_web_extract_sources}. " <>
          "Each is a recurring scrape + AI extraction. Consolidate to fewer pages, use a dedicated topic " <>
          "(weather, markets, sports, news/feed, events…) where one exists, or drop the least-important sources."
      ]
    else
      []
    end
  end

  #  Validate the Topics Themselves — both one-shot (fetch_data) and live
  #  (subscribe_notification) data actions carry a "topic".
  defp validate_topics(topic_actions) do
    Enum.reduce(topic_actions, [], fn {action_id, action_def}, acc ->
      if action_def["type"] in ["fetch_data", "subscribe_notification", "collection_fetch"] do
        topic = action_def["topic"]

        cond do
          topic not in allowed_topics() ->
            [
              "Action '#{action_id}' uses an invalid topic: '#{topic}'. Allowed topics: #{inspect(Autogenesis.TopicReference.available_topics())}"
              | acc
            ]

          # PARAM ALLOWLIST: a sports fetch with an unsupported league fails
          # silently at runtime (empty section, no error) — catch it here so it
          # routes to fix_code instead of shipping a dead feature.
          msg = sports_league_error(action_id, topic, action_def["params"]) ->
            [msg | acc]

          msg = events_kind_error(action_id, topic, action_def["params"]) ->
            [msg | acc]

          true ->
            acc
        end
      else
        acc
      end
    end)
  end

  defp expand_topic_actions(actions) when is_map(actions) do
    Enum.flat_map(actions, fn {action_id, action_def} ->
      expand_topic_action(action_def, action_id)
    end)
  end

  defp expand_topic_actions(_), do: []

  defp expand_trigger_topic_actions(triggers) when is_list(triggers) do
    triggers
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"do" => actions}, i} -> expand_inline_actions(List.wrap(actions), "trigger[#{i}].do")
      _ -> []
    end)
  end

  defp expand_trigger_topic_actions(_), do: []

  defp expand_inline_actions(actions, prefix) when is_list(actions) do
    Enum.flat_map(actions, &expand_topic_action(&1, prefix))
  end

  defp expand_inline_actions(_actions, _prefix), do: []

  defp expand_topic_action(%{"type" => type} = action_def, action_id)
       when type in ["fetch_data", "subscribe_notification", "collection_fetch"] do
    [{action_id, action_def}] ++ expand_nested_topic_actions(action_def, action_id)
  end

  defp expand_topic_action(%{"type" => "sequence", "steps" => steps}, action_id)
       when is_list(steps) do
    Enum.flat_map(steps, &expand_topic_action(&1, "#{action_id}.sequence"))
  end

  defp expand_topic_action(%{"type" => "conditional"} = action_def, action_id) do
    Enum.flat_map(
      List.wrap(action_def["on_true"]),
      &expand_topic_action(&1, "#{action_id}.on_true")
    ) ++
      Enum.flat_map(
        List.wrap(action_def["on_false"]),
        &expand_topic_action(&1, "#{action_id}.on_false")
      )
  end

  defp expand_topic_action(_action_def, _action_id), do: []

  defp expand_nested_topic_actions(
         %{"type" => "subscribe_notification", "on_fire" => on_fire},
         action_id
       )
       when is_list(on_fire) do
    Enum.flat_map(on_fire, &expand_topic_action(&1, "#{action_id}.on_fire"))
  end

  defp expand_nested_topic_actions(_action_def, _action_id), do: []

  # Returns an error string when a sports action names a league the provider
  # can't serve, otherwise nil. Only checks when a league is actually present
  # (a bare/templated value is left to other validators).
  defp sports_league_error(action_id, "sports", %{"league" => league}) when is_binary(league) do
    # Skip state-driven values ($state/$local/$action_payload) — resolved at runtime.
    # Otherwise ask the provider to resolve it (curated map OR dynamic catalog).
    # Reject ONLY on a definitive :not_found — a :transient API hiccup must not
    # fail an otherwise-valid build.
    if String.starts_with?(league, "$") do
      nil
    else
      case Autogenesis.Providers.Sports.resolve_league(league) do
        {:error, :not_found} ->
          "Action '#{action_id}' fetches sports for league '#{league}', which the sports provider can't serve. " <>
            "Do NOT substitute a different league or competition — wrong data is worse than none. " <>
            "REMOVE this live sports fetch and keep the app honest: bake researched results into state, " <>
            "or show an EmptyState explaining live scores aren't available for this league."

        _ ->
          nil
      end
    end
  end

  defp sports_league_error(_action_id, _topic, _params), do: nil

  # events must name a supported kind; an unsupported one fetches nothing at
  # runtime, so catch it here and route to fix_code (drop or pick a real kind).
  defp events_kind_error(action_id, "events", %{"kind" => kind}) when is_binary(kind) do
    if String.starts_with?(kind, "$") or Autogenesis.Providers.Events.normalize_kind(kind) do
      nil
    else
      "Action '#{action_id}' uses events kind '#{kind}', which isn't supported. " <>
        "Supported kinds: #{Enum.join(Autogenesis.Providers.Events.kinds(), ", ")}. " <>
        "For other dated data, use web_extract against a source page instead."
    end
  end

  defp events_kind_error(action_id, "events", _params) do
    "Action '#{action_id}' (events) requires a \"kind\" param " <>
      "(#{Enum.join(Autogenesis.Providers.Events.kinds(), ", ")})."
  end

  defp events_kind_error(_action_id, _topic, _params), do: nil

  # Validate UI Bindings Against Schemas
  defp validate_ui_bindings(topic_actions, roots, actions) do
    # Create a map of state targets to their data topic. e.g., %{"weather_miami" => "weather"}
    # Only fetch_data targets have a fixed output schema worth checking; we skip
    # subscribe_notification (its target shape is app-defined) and user_activity.
    fetch_targets =
      Enum.reduce(topic_actions, %{}, fn {_id, action}, acc ->
        # History-mode fetches produce a time-series shape (label/value/
        # captured_at entries), not the topic's live schema — skip them.
        history? = is_map(action["params"]) and action["params"]["history"] in [true, "true"]

        if action["type"] == "fetch_data" and is_binary(action["target"]) and
             not history? and Map.has_key?(@topic_fields, action["topic"]) do
          Map.put(acc, normalize_target(action["target"]), action["topic"])
        else
          acc
        end
      end)

    #  Recursively find every $state.X.Y binding across ALL screen roots
    # Validate UI bindings AND action-to-action plumbing. The latter catches a
    # geocode step followed by `$local.geo.name` even though geocode actually
    # returns `formatted` — a validator-legal action sequence that otherwise
    # fails only at runtime.
    bindings = Enum.flat_map(roots ++ [actions], &extract_bindings/1)

    #  Cross-reference bindings against the known topic schemas
    Enum.reduce(bindings, [], fn {target, field}, acc ->
      case Map.get(fetch_targets, target) do
        # Not a fetch_data target (it's normal state), so we ignore it
        nil ->
          acc

        topic ->
          allowed_fields = Map.get(@topic_fields, topic, [])
          # Numeric "fields" are list indexing into a list-shaped target
          # (sports scoreboard, markets watchlist, news), e.g.
          # $state.scores.0.home_team extracts {scores, "0"}. Skip those —
          # per-item fields are read through the List iterator instead.
          if not Regex.match?(~r/^\d+$/, field) and field not in allowed_fields do
            [
              "Binding to '#{target}.#{field}' is invalid! The topic '#{topic}' does not output '#{field}'. You MUST use one of these exact fields: #{inspect(allowed_fields)}"
              | acc
            ]
          else
            acc
          end
      end
    end)
  end

  # --- Deep Tree Walker to find $state.TARGET.FIELD ---
  defp extract_bindings(node) when is_map(node) do
    Enum.flat_map(node, fn {_k, v} -> extract_bindings(v) end)
  end

  defp extract_bindings(list) when is_list(list) do
    Enum.flat_map(list, &extract_bindings/1)
  end

  defp extract_bindings(value) when is_binary(value) do
    # Scans strings like "Temp: $state.weather_miami.temperature" and action
    # plumbing like "$local.partner_geo.formatted".
    # Captures target ("weather_miami") and field ("temperature")
    Regex.scan(~r/\$(?:state|local)\.([a-zA-Z0-9_]+)\.([a-zA-Z0-9_]+)/, value)
    |> Enum.map(fn [_, target, field] -> {target, field} end)
  end

  defp extract_bindings(_), do: []

  defp normalize_target("$state." <> key), do: key
  defp normalize_target("$local." <> key), do: key
  defp normalize_target(key), do: key
end
