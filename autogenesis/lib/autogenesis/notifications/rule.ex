defmodule Autogenesis.Notifications.Rule do
  @moduledoc """
  Ecto schema for a notification subscription.

  A Rule links a user to a (build, topic, params, trigger) combination. The
  sweeper polls due rules every minute (default poll_interval_minutes=5).
  When a rule's trigger fires, the sweeper:

    1. Writes the resolved data into the build's app_state under target_state_key
       (so open clients see the new value via the build channel's state_updated push).
    2. Pushes a notification_delivered event on user:<user_id> so the launcher
       can badge.

  Trigger expressions:
    - `"$changed"`         — fire whenever the resolved data's content_hash differs from last poll.
    - any Abacus expression — fire when the expression evaluates true. The sweeper
                              exposes the resolved data under `$state.<topic>.<field>`.
                              Example: `"$state.weather.temperature_raw > 80"`.

  Dedup is enforced by a unique index on (user_id, build_id, dedup_key). The
  dedup_key is computed at changeset time from a stable hash of the rule's
  semantic fields. See `compute_dedup_key/1`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :id, autogenerate: true}

  schema "notification_rules" do
    field :user_id, :integer
    field :build_id, :integer

    # Topic + params identify what to fetch (matches DataResolver.fetch/2).
    field :topic, :string
    field :params, :map, default: %{}

    # When the trigger fires.
    field :trigger_clauses, {:array, :map}, default: []
    field :trigger_combinator, :string, default: "and"

    # Where in the build's state to write the resolved data.
    field :target_state_key, :string, default: "live_data"

    # Sweeper polling cadence.
    field :poll_interval_minutes, :integer, default: 5

    # Sweeper state — managed by the sweeper, not the user.
    field :last_checked_at, :utc_datetime
    field :last_known_value, :string

    # EVENT-ALERTS-PLAN §3.1: did the clauses match at the last evaluation? A
    # rule fires on the CROSSING from false to true, never while it stays
    # true — see `Trigger.crossing/3`. Written by both evaluation lanes.
    field :last_matched, :boolean, default: false

    # EVENT-ALERTS-PLAN §7 R7: the `Autogenesis.EventAlert` shape an event
    # alert was compiled from, so "Change it" re-previews from it. nil for
    # every other rule. Not part of the dedup key.
    field :shape, :map

    # Stable hash for dedup. Set automatically by the changeset.
    field :dedup_key, :string

    field :display_text, :string
    field :message_template, :string

    # Optional inline actions run server-side when the rule fires (in addition
    # to delivering the alert). The fetched value is available at
    # $state.<target_state_key>. For data mutations (log to a collection, flip a
    # flag) — not navigation/toasts.
    field :on_fire_actions, {:array, :map}, default: []

    # Pause/resume: a disabled rule keeps its row (history, dedup identity)
    # but is excluded from evaluation everywhere — evaluator, sweeper, and
    # boot rehydration.
    field :enabled, :boolean, default: true

    # Per-rule delivery channels: "in_app" (always — the History/badge), plus
    # optionally "email" and/or "push". The user picks these per alert. NOT part
    # of the dedup key (delivery preference, not semantic identity), so changing
    # channels edits the same rule rather than forking a new one.
    field :channels, {:array, :string}, default: ["in_app"]

    # Health summary — stamped by AutomationLog on every fire / effect error,
    # so "is this rule alive?" is one indexed read (full history lives in
    # automation_events).
    field :last_fired_at, :utc_datetime
    field :last_error, :string
    field :fire_count, :integer, default: 0

    # Baseline-relative rules ("drops 10% from now"): creation-time snapshot
    # %{"value","pct","direction","field","at"}. The clause itself is compiled
    # to an absolute threshold; this drives re-baselining after each fire.
    field :baseline, :map

    # The user's original sentence, so "Fix" can re-translate the same intent
    # after the target build evolves.
    field :source_prompt, :string
    field :agent_grant_id, :integer

    # Set when the SYSTEM paused this rule (build evolved away its target).
    # nil = healthy. User-paused rules have enabled=false and no reason.
    field :paused_reason, :string

    timestamps()
  end

  @required ~w(user_id topic trigger_clauses trigger_combinator)a
  @optional ~w(build_id params target_state_key poll_interval_minutes display_text message_template enabled on_fire_actions channels baseline source_prompt paused_reason last_matched shape agent_grant_id)a

  def changeset(rule, attrs) do
    rule
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
    |> validate_inclusion(:poll_interval_minutes, 1..1440,
      message: "must be between 1 minute and 24 hours"
    )
    |> validate_length(:topic, min: 1, max: 50)
    |> validate_length(:target_state_key, min: 1, max: 100)
    |> put_dedup_key()
  end

  # The dedup key is what makes "find or create" reliable. We hash the
  # semantic content of the rule (topic + normalized params + expression +
  # target key) so two identical rules collide regardless of map ordering.
  defp put_dedup_key(changeset) do
    if changeset.valid? do
      topic = get_field(changeset, :topic)
      params = get_field(changeset, :params) || %{}
      target = get_field(changeset, :target_state_key) || "live_data"
      clauses = get_field(changeset, :trigger_clauses) || []
      combinator = get_field(changeset, :trigger_combinator) || "and"
      baseline = get_field(changeset, :baseline)

      key =
        compute_dedup_key(%{
          topic: topic,
          params: params,
          target: target,
          clauses: dedup_clauses(clauses, baseline),
          combinator: combinator
        })

      put_change(changeset, :dedup_key, key)
    else
      changeset
    end
  end

  @doc """
  Compute a stable dedup hash. Used by the changeset (atom-keyed canonical form)
  and by find_or_create_rule (raw attrs map with string keys).
  """
  def compute_dedup_key(%{
        topic: topic,
        params: params,
        clauses: clauses,
        combinator: combinator,
        target: target
      }) do
    normalized = %{
      topic: topic,
      params: params || %{},
      clauses: clauses || [],
      combinator: combinator || "and",
      target: target
    }

    :crypto.hash(:md5, :erlang.term_to_binary(normalized))
    |> Base.encode16(case: :lower)
  end

  # Adapter for string-keyed attrs maps (from find_or_create_rule).
  def compute_dedup_key(%{"topic" => _} = attrs) do
    compute_dedup_key(%{
      topic: attrs["topic"],
      params: attrs["params"],
      clauses: dedup_clauses(attrs["trigger_clauses"], attrs["baseline"]),
      combinator: attrs["trigger_combinator"],
      target: attrs["target_state_key"]
    })
  end

  @doc """
  The clause list used for dedup hashing. Baseline rules compile their clause
  to an absolute threshold that DEPENDS ON CREATION TIME ("drops 10% from
  now" at $61k vs at $58k), so hashing the raw clause would make the same
  sentence create a new rule every time. Instead we hash the baseline's
  semantic identity (field + pct + direction) — re-asking re-arms the ONE
  existing rule with a fresh snapshot rather than stacking duplicates.
  """
  def dedup_clauses(_clauses, %{} = baseline) when map_size(baseline) > 0 do
    [%{"baseline" => Map.take(baseline, ["field", "pct", "direction"])}]
  end

  def dedup_clauses(clauses, _baseline), do: clauses || []
end
