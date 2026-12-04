defmodule Autogenesis.Pulse do
  @moduledoc """
  EVENTS PIVOT (home rail): the ONE headline stat a page may project into
  platform chrome — the rail row's subtitle, share cards, notifications.

  THE PROBLEM. The rail is platform UI, and platform chrome cannot read
  arbitrary generated `$state` — "12 of 20 claimed" lives in a schema one
  generation invented. The answer is a server-side derived index, at its
  smallest.

  THE CONTRACT. An AST may declare a single top-level `"pulse"` string — an
  interpolation template over `$state` paths:

      "pulse": "$state.claimed_count of $state.total_slots claimed"

  Plain words stay literal; each `$state.<path>` token is replaced with the
  live value (deep paths with dots; a missing/complex value renders as ""
  and the resolved text collapses its whitespace). No expressions, no
  formatter pipes, no other roots — a headline is a phrase, not a program;
  anything that needs computing becomes a derived key first, which also
  keeps the value identical on the page and the rail.

  MONEY IS THE ONE THING THIS FORMATS, and it is not a pipe: the model never
  asks for it. Two keys are already DECLARED as the numbers of an `amount`
  outcome — `outcome_source` (what has been raised) and `goal_target` (the
  host's finish line) — so when those tokens appear in a template the platform
  renders them with the event's own currency: "£1,240 of £2,000 pledged". A
  fundraiser's rail row and share card were the last place a bare number was
  standing after `Outcome` learned to read the declared one, and asking the
  model for a currency symbol was never the answer — it does not know the
  viewer, the event's currency lives on the build, and a symbol baked into
  generated prose is wrong the moment the host changes it.

  THE PLUMBING (all server-side, zero per-list AST parsing):
    * `Builds.sync_schedules/2` indexes the template into the `"pulse_spec"`
      Store row at every persist (absent template deletes it) — same pattern
      as the reminders index;
    * the StateServer resolves it against internal app_state after each
      write, caching the TEXT in the `"pulse"` Store row (put_quiet — the
      rail reads it on the next list, nothing renders it live);
    * `ChannelSerializers` batch-reads the cached rows (`get_raw_many`) and
      ships `"pulse"` on build summaries/details. nil when undeclared.

  Internal surface only: the rail is the OWNER's and MEMBERS' view of their
  own page, and the internal state row is that page's runtime truth.
  """

  alias Autogenesis.Sandbox

  @max_template 160
  @max_text 120

  @doc "The declared pulse template of an AST; nil when absent/invalid."
  def spec(%{"pulse" => t}) when is_binary(t) do
    case String.trim(t) do
      "" -> nil
      trimmed -> String.slice(trimmed, 0, @max_template)
    end
  end

  def spec(_), do: nil

  @doc """
  The state keys in this AST whose numbers are MONEY, from the declarations the
  platform already holds: the `amount` outcome's running total and the host's
  target. Nothing new to author, and nothing to guess — a page that declares
  neither gets no formatting, which is the same bare number it has today.
  """
  def money_keys(ast) when is_map(ast) do
    [Autogenesis.Outcome.amount_source(ast), Autogenesis.Outcome.goal_target(ast)]
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  def money_keys(_), do: []

  @doc """
  Which of the indexed candidates are ACTUALLY money for this build. An
  `amount` outcome's running total and target are; every other kind's target is
  a count of people or things, and a currency symbol on it is a bug on three
  surfaces at once (the rail, the share card and the desk). A spec with no
  indexed kind predates the indexing and keeps its existing formatting rather
  than silently losing it — the next persist or detail edit re-indexes it.

  Public so a test can pin the rule without standing up a build and a store.
  """
  def money_for(%{} = spec) do
    case Map.get(spec, "kind") do
      "amount" -> Map.get(spec, "money") || []
      k when is_binary(k) -> []
      _ -> Map.get(spec, "money") || []
    end
  end

  def money_for(_), do: []

  @doc """
  Index (or clear) a build's pulse template from its AST. Called from the
  persist path alongside the schedule/reminder indexes.
  """
  def sync_from_ast(build_id, ast, outcome_kind \\ nil) do
    case spec(ast) do
      nil ->
        Sandbox.Store.delete(build_id, "pulse_spec")
        Sandbox.Store.delete(build_id, "pulse")

      template ->
        # The currency is a BUILD column and this runs from the AST persist, so
        # it is indexed separately by set_currency/2 and preserved here — losing
        # it on an evolve would silently un-format every rail row.
        held =
          case Sandbox.Store.get_raw(build_id, "pulse_spec", nil) do
            %{} = prior -> Map.take(prior, ["currency", "kind"])
            _ -> %{}
          end

        # The OUTCOME KIND, indexed for the same reason the currency is: it is a
        # BUILD column and the write path must not load a build to find out
        # whether a number is money. Without it `money_keys` handed the resolver
        # a goal_target on ANY outcome, so "30 of 30 committed" on a people goal
        # rendered "£30 of £30" on the rail, the share card and the desk — and
        # since a goal lifecycle defaults through drive to an `amount` outcome,
        # that was the DEFAULT path for exactly the "only runs if 30 commit"
        # shape. A build whose kind has never been indexed keeps today's
        # formatting and heals on its next persist or detail edit.
        kind = if is_binary(outcome_kind) and outcome_kind != "", do: outcome_kind

        Sandbox.Store.put_quiet(
          build_id,
          "pulse_spec",
          held
          |> Map.merge(%{"template" => template, "money" => money_keys(ast)})
          |> then(fn spec -> if kind, do: Map.put(spec, "kind", kind), else: spec end)
        )
    end

    :ok
  rescue
    # Indexing is housekeeping — it must never fail a persist.
    _ -> :ok
  end

  @doc """
  Resolve a template against a state map: every `$state.<path>` token becomes
  its value ("" when missing or non-scalar), whitespace collapsed. Returns
  nil when the result is empty — a blank pulse should render as no pulse.
  """
  def resolve(template, state), do: resolve(template, state, [])

  @doc """
  The same resolution, told which tokens are money and in what currency:

      resolve(t, state, money: ["raised", "goal"], currency: "GBP")

  A money token renders through `Autogenesis.Money`, so it groups its thousands
  and takes the event's symbol — and with no currency indexed it still groups,
  because "1,240" is right in every currency and "$1,240" is only right in some.
  Every other token resolves exactly as before.
  """
  def resolve(template, state, opts) when is_binary(template) and is_map(state) and is_list(opts) do
    money = opts |> Keyword.get(:money, []) |> Enum.filter(&is_binary/1)
    currency = Keyword.get(opts, :currency)

    text =
      Regex.replace(~r/\$state\.[A-Za-z0-9_.]+/, template, fn token ->
        path = String.split(String.trim_leading(token, "$state."), ".")
        money? = hd(path) in money and length(path) == 1

        case deep_get(state, path) do
          v when money? and (is_integer(v) or is_float(v)) ->
            Autogenesis.Money.format(v, currency)

          v when is_binary(v) -> v
          v when is_integer(v) -> Integer.to_string(v)
          v when is_float(v) -> format_float(v)
          true -> "yes"
          false -> "no"
          # Arrays read as their size — "$state.claims of 12" reads naturally.
          v when is_list(v) -> Integer.to_string(length(v))
          _ -> ""
        end
      end)
      |> String.replace(~r/\s+/, " ")
      |> String.trim()

    case text do
      "" -> nil
      t -> String.slice(t, 0, @max_text)
    end
  end

  def resolve(_, _, _), do: nil

  @doc """
  Index the build's OUTCOME KIND beside the template, exactly as `set_currency/2`
  indexes the currency and for the same reason — the resolver runs inside the
  state write path and must not load a build to decide whether a number is money.
  Only an `amount` outcome's numbers are money; a headcount target is a count of
  people and a currency symbol on it is a bug on three surfaces at once.
  """
  def set_outcome_kind(build_id, kind) do
    case Sandbox.Store.get_raw(build_id, "pulse_spec", nil) do
      %{"template" => _} = spec ->
        next =
          case kind do
            k when is_binary(k) ->
              case String.trim(k) do
                "" -> Map.delete(spec, "kind")
                trimmed -> Map.put(spec, "kind", trimmed)
              end

            _ ->
              Map.delete(spec, "kind")
          end

        Sandbox.Store.put_quiet(build_id, "pulse_spec", next)

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Index the event's currency beside its template, so the write path can format
  money without loading the build on every state change.

  Called from the details edit, which is the only place the currency moves. A
  build with no pulse template gets nothing — there is no row to hang it on and
  nothing to format.
  """
  def set_currency(build_id, currency) do
    case Sandbox.Store.get_raw(build_id, "pulse_spec", nil) do
      %{"template" => _} = spec ->
        next =
          case currency do
            c when is_binary(c) ->
              case String.trim(c) do
                "" -> Map.delete(spec, "currency")
                trimmed -> Map.put(spec, "currency", String.upcase(trimmed))
              end

            _ ->
              Map.delete(spec, "currency")
          end

        Sandbox.Store.put_quiet(build_id, "pulse_spec", next)

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Recompute and cache the pulse TEXT for a build from freshly-written
  internal state. Called by the StateServer inside the write path; put_quiet
  because the rail polls it on list, nothing subscribes.
  """
  def refresh(build_id, state) when is_map(state) do
    case Sandbox.Store.get_raw(build_id, "pulse_spec", nil) do
      %{"template" => template} = spec when is_binary(template) ->
        opts = [money: money_for(spec), currency: Map.get(spec, "currency")]

        case resolve(template, state, opts) do
          nil -> Sandbox.Store.delete(build_id, "pulse")
          text -> Sandbox.Store.put_quiet(build_id, "pulse", %{"text" => text})
        end

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  # ---- internals -----------------------------------------------------------

  defp deep_get(value, []), do: value

  defp deep_get(%{} = map, [h | t]), do: deep_get(Map.get(map, h), t)

  defp deep_get(list, [h | t]) when is_list(list) do
    case Integer.parse(h) do
      {i, ""} -> deep_get(Enum.at(list, i), t)
      _ -> nil
    end
  end

  defp deep_get(_, _), do: nil

  defp format_float(f) do
    # "640.0" reads as clutter in a headline; whole floats print whole.
    if f == Float.round(f), do: Integer.to_string(trunc(f)), else: Float.to_string(f)
  end
end
