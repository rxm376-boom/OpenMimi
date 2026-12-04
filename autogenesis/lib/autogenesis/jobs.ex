defmodule Autogenesis.Jobs do
  @moduledoc """
  MIMI'S JOBS, AS ONE ANSWER (ASSISTANT-BLUEPRINT §4.3, Sep 21 2026).

  What Mimi may do on an event lives in seven Store rows: `manager` (the act
  master and most families, the page switch, the co-host privilege),
  `auto_care` (weather and coverage, with the approved coverage words),
  `auto_chase` (when the asks go – ASKING-PLAN), `watch_off` (what is
  paused), `arc` (the countdown), `words` (messages switched off) and
  `screen_rules`. Every job had to be taught to four modules and the app
  worked each position out for itself from four of those rows, with its own
  copy of the family list.

  This module is the one reader and writer of a job's POSITION. The rows stay
  where they are (the words stay in `Words`, the rules in `Screening`) – the
  owner's ruling was "whatever gets us to the best UX", and one owner of the
  answer gets there without moving data nobody reads twice.

  ## Positions

    * `"off"`    – Mimi leaves it alone (the Running row is paused).
    * `"ask"`    – Mimi watches it, gets it ready and asks the host first: a
                   Needs-you row with the words, one tap. (Was "Tell me".)
    * `"handle"` – Mimi does it; anything that reaches guests shows in Coming
                   up first (`Autogenesis.Intents`).
    * `"on"`     – for a job Mimi can only ever watch or run as it stands (the
                   countdown, the room, the page's own automations).

  A guard (a family whose silence would hide something the host must know)
  has no positions at all: it is always on.
  """

  alias Autogenesis.{Manager, Running, Sandbox}

  @doc """
  Does this event have anything handed to Mimi? One or two small Store reads,
  so every change on every event can ask it before queueing any work.
  """
  def any_handed_over?(build_id) when is_integer(build_id) do
    manager? =
      case Sandbox.Store.get_raw(build_id, "manager", nil) do
        # Weather and coverage keep their switch in `auto_care`, under the
        # same master – so the master on is enough to look there too.
        %{"act" => %{"on" => true} = act} ->
          Enum.any?(act, fn {k, v} -> k != "on" and v == true end) or
            match?(%{"weather" => true}, Sandbox.Store.get_raw(build_id, "auto_care", nil)) or
            match?(%{"coverage" => true}, Sandbox.Store.get_raw(build_id, "auto_care", nil))

        _ ->
          false
      end

    manager?
  rescue
    _ -> false
  end

  def any_handed_over?(_), do: false

  @doc """
  Every job on this event with its position, for the jobs screen: the
  Running rows (minus what the HOST set up – their alerts and, since
  AUTOMATIONS, Sep 25 2026, their automations: area "yours", the desk's
  group under Coming up) each carrying `"position"` and `"positions"`.
  """
  def list(build, user_id, running \\ nil) do
    settings = Manager.settings_for(build)
    owner? = Map.get(build, :owner_id) == user_id
    may? = is_integer(user_id) and Manager.may_hand_over?(build, user_id)

    (running || Running.list_json(build, user_id))
    |> Enum.reject(fn row ->
      (row["kind"] == "alert" or row["area"] == "yours") and
        not String.starts_with?(row["id"], ["agent-reminder:", "proposed-reminder:"])
    end)
    |> Enum.map(fn row ->
      row
      |> Map.put("position", position(row, settings))
      |> Map.put("positions", positions(row, owner?, may?))
    end)
  end

  @doc "The position a Running row is in, over the manager's settings."
  def position(%{"id" => "watch:" <> family} = row, settings) do
    cond do
      row["enabled"] != true -> "off"
      family == "shape" -> if(Manager.shapes?(settings, "add") or Manager.shapes?(settings, "tidy"), do: "handle", else: "ask")
      family in Manager.act_families() -> if(Manager.acts?(settings, family), do: "handle", else: "ask")
      true -> "on"
    end
  end

  def position(%{"enabled" => true}, _settings), do: "on"
  def position(_row, _settings), do: "off"

  @doc """
  The positions this viewer may choose between. `[]` for a guard. Handing a
  job TO Mimi needs the owner, or a co-host while the owner allows it; the
  page is the owner's alone. Taking one back is any host's, so a co-host who
  may not hand over still sees Off and Ask me.
  """
  def positions(%{"id" => "watch:" <> family} = row, owner?, may?) do
    pausable? = row["pausable"] == true

    cond do
      family == "shape" -> if(owner?, do: ~w(off ask handle), else: ~w(off ask))
      # A guard that Mimi can act on (the change notice) has no Off, and
      # still has Ask me / Handle it.
      family in Manager.act_families() -> if(pausable?, do: ["off"], else: []) ++ ["ask"] ++ if(may?, do: ["handle"], else: [])
      pausable? -> ~w(off on)
      true -> []
    end
  end

  def positions(%{"cancellable" => true}, _owner?, _may?), do: []
  def positions(%{"pausable" => true}, _owner?, _may?), do: ~w(off on)
  def positions(_row, _owner?, _may?), do: []

  @doc """
  Move one job. What the app used to do in four calls, here in one, with the
  same rules:

    * to Off: take it back from Mimi if she had it, then pause the row;
    * off to anything: resume the row first;
    * to Ask me from Handle it: take it back;
    * to Handle it: hand it over. If the act master was off, every OTHER
      family's raised flag is lowered in the same write – waitlist and
      questions read "on unless off", so turning the master on for one job
      must not quietly hand over the rest.

  The asks to people who haven't answered are part of the countdown since
  ASKING-PLAN – not a family handed to Mimi.

  Returns `{:ok, from}` | `{:error, message}`.
  """
  def set(build, row_id, to, user_id) when is_binary(row_id) and to in ~w(off ask handle on) do
    row = Enum.find(Running.list_json(build, user_id), &(&1["id"] == row_id)) || rowless(row_id)
    settings = Manager.settings_for(build)
    owner? = build.owner_id == user_id
    may? = is_integer(user_id) and Manager.may_hand_over?(build, user_id)

    cond do
      is_nil(row) ->
        {:error, "That job isn't on this event."}

      to not in positions(row, owner?, may?) ->
        # The co-host refusal only where Handle it exists at all – an On/Off
        # job (the countdown, the asks) has no Handle it for anybody.
        handable? = "ask" in positions(row, owner?, may?)

        {:error,
         if(to == "handle" and handable?, do: "The owner hasn't let co-hosts hand jobs to Mimi.", else: "That job can't be set that way.")}

      true ->
        from = position(row, settings)
        family = family_of(row_id)

        with :ok <- step_off(build, row, from, to, family, user_id),
             :ok <- step_resume(build, row, from, to, user_id),
             :ok <- step_release(build, from, to, family),
             :ok <- step_hand_over(build, to, family, settings) do
          Autogenesis.Funnel.track("job_position_set", %{
            user_id: user_id,
            build_id: build.id,
            props: %{"job" => family || row_id, "from" => from, "to" => to, "door" => "jobs"}
          })

          {:ok, from}
        end
    end
  end

  def set(_build, _row_id, _to, _user_id), do: {:error, "That job can't be set that way."}

  # THE ONE ACT FAMILY WITH NO RUNNING ROW. "alerts" is Mimi answering the
  # host's own RSVP alerts; the alerts themselves are the rows ("alert:<id>"),
  # so the family has none of its own and its switch lives on each alert's
  # page. It still moves through here, so it gets the same master rule as
  # every other job (turning the master on must not hand over the rest).
  # Never pausable: Off is the alert's own pause, not this.
  defp rowless("watch:alerts"), do: %{"id" => "watch:alerts", "enabled" => true, "pausable" => false}
  defp rowless(_), do: nil

  @doc "The native alert-effects switch shown on an alert's detail page."
  def alert_control(build, user) do
    row = rowless("watch:alerts")
    row
    |> Map.merge(%{"title" => "Let alerts act on this event", "kind" => "watch", "audience" => "event"})
    |> Map.put("position", position(row, Manager.settings_for(build)))
    |> Map.put("positions", positions(row, build.owner_id == user, Manager.may_hand_over?(build, user)))
  end

  defp step_off(build, row, from, "off", family, user_id) do
    with :ok <- (if from == "handle" and is_binary(family), do: release(build, family), else: :ok) do
      if row["pausable"] == true, do: ok(Running.set_enabled(build, row["id"], false, user_id)), else: :ok
    end
  end

  defp step_off(_build, _row, _from, _to, _family, _user_id), do: :ok

  defp step_resume(build, row, "off", to, user_id) when to != "off",
    do: ok(Running.set_enabled(build, row["id"], true, user_id))

  defp step_resume(_build, _row, _from, _to, _user_id), do: :ok

  defp step_release(build, "handle", "ask", family) when is_binary(family), do: release(build, family)
  defp step_release(_build, _from, _to, _family), do: :ok

  defp step_hand_over(build, "handle", "shape", _settings),
    do: ok(Manager.set(build, %{"shape" => %{"on" => true}}))

  defp step_hand_over(build, "handle", family, settings) when is_binary(family) do
    raise_master(build, family, settings)
  end

  defp step_hand_over(_build, _to, _family, _settings), do: :ok

  # THE MASTER WAS OFF, so nothing was being handled – but the families
  # underneath still hold flags. Lower every other raised one in the same
  # write, then raise this one.
  defp raise_master(build, family, settings) do
    act = settings["act"] || %{}

    params =
      if act["on"] == true do
        %{"on" => true}
      else
        Manager.act_families()
        |> Enum.reject(&(&1 == family))
        |> Enum.filter(&(act[&1] == true))
        |> Map.new(&{&1, false})
        |> Map.put("on", true)
      end

    params = Map.put(params, family, true)
    ok(Manager.set(build, %{"act" => params}))
  end

  @doc "Take one job back from Mimi. The watcher keeps running."
  def release(build, "shape"), do: ok(Manager.set(build, %{"shape" => %{"on" => false}}))

  def release(build, family), do: ok(Manager.set(build, %{"act" => %{family => false}}))

  defp family_of("watch:" <> family), do: family
  defp family_of(_), do: nil

  defp ok({:ok, _}), do: :ok
  defp ok({:ok, _, _}), do: :ok
  defp ok(:ok), do: :ok
  defp ok({:error, msg}) when is_binary(msg), do: {:error, msg}
  defp ok({:error, :not_pausable}), do: {:error, "That one always stays on."}
  defp ok({:error, _}), do: {:error, "Couldn't change that just now."}
  defp ok(_), do: :ok
end
