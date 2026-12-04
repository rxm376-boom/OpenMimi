defmodule Autogenesis.MimiDefaults do
  @moduledoc """
  "RUN IT THE WAY YOU USUALLY DO" – a host's own setup for Mimi, carried to
  their new events (ASSISTANT-BLUEPRINT §3.7; owner, Sep 21 2026: saved
  quick-settings for jobs, written messages and saved theme, the way looks
  already work).

  THE PRECEDENT is a Saved Look marked "use on new events", and this follows
  it exactly: the host chooses, from an event they have set up, to make its
  Mimi setup their usual; every new event they create starts from it. Nothing
  is learned or inferred and no event reads another event's records – it is
  the host's own choices, stored on the account (`users.host_defaults`, the
  map SEND-PLAN §1 opened for "My usual setup"), copied in at creation.

      host_defaults["mimi"] = %{
        "jobs"    => %{family => "off" | "ask" | "handle"},
        "words"   => %{words_id => text},         # the host's rewrites
        "asking"  => %{"on" => bool, "off" => [moment]},  # ASKING-PLAN
        "chase"   => text | nil,                   # (before ASKING-PLAN) read on apply only
        "answers" => [%{"q", "a"}],                # their own saved answers
        "saved_at" => iso
      }

  Live answers (the event's details) never travel – their words belong to the
  event they were drawn from. The same rule as a look: a default may be more
  private than the last event, never more public, and nothing here touches
  who can see anything.
  """

  require Logger

  alias Autogenesis.{Answers, AskSchedule, AutoChase, Jobs, Manager, Repo, Sandbox, Words}
  alias Autogenesis.Accounts.User

  @doc "The host's usual Mimi setup, or nil."
  def get(%User{host_defaults: %{"mimi" => %{} = m}}), do: m
  def get(user_id) when is_integer(user_id), do: user_id |> user() |> get()
  def get(_), do: nil

  @doc """
  Make this event's Mimi setup the host's usual: every job's position, the
  words they rewrote, whether Mimi asks the people who haven't answered (and
  which of those asks they switched off), and their own saved answers.
  """
  def save_from(build, user_id) when is_integer(user_id) do
    jobs =
      build
      |> Jobs.list(user_id)
      |> Enum.filter(&(String.starts_with?(&1["id"], "watch:") and "handle" in (&1["positions"] || [])))
      |> Map.new(fn j -> {String.replace_prefix(j["id"], "watch:", ""), j["position"]} end)

    # ASKING-PLAN: the asks are On/Off, not a job handed over, so they ride
    # on their own. Where the host moved a moment is left behind – days
    # before one event's answer-by mean nothing on the next one's runway.
    asking = %{"on" => AutoChase.on?(build.id), "off" => AskSchedule.off_moments(AutoChase.effective_row(build, AutoChase.get(build.id), :rsvp))}

    mimi = %{
      "jobs" => jobs,
      # What the HOST wrote – never Mimi's words for this one event.
      "words" => Words.host_texts(build.id),
      "asking" => asking,
      "answers" => Answers.own(build),
      "saved_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    }

    with {:ok, _} <- put(user_id, mimi) do
      Autogenesis.Funnel.track("host_defaults_saved", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"parts" => parts(mimi)}
      })

      {:ok, summary(mimi)}
    end
  end

  @doc "Stop starting new events from it."
  def clear(user_id) when is_integer(user_id) do
    with {:ok, _} <- put(user_id, nil), do: {:ok, nil}
  end

  @doc """
  A creation door's one call, beside `SavedLooks.wear_default/3`: start this
  new event from the host's usual setup. Never raises into the create.
  """
  def apply(build_id, user_id, door) when is_integer(build_id) and is_integer(user_id) do
    case get(user_id) do
      %{} = m ->
        build = Sandbox.get_build!(build_id)

        for {family, pos} <- m["jobs"] || %{}, pos in ~w(off ask handle), family in Manager.act_families() or family == "shape" do
          Jobs.set(build, "watch:" <> family, pos, user_id)
        end

        case m["words"] do
          %{} = texts when map_size(texts) > 0 ->
            Enum.each(texts, fn {id, text} -> if is_binary(text) and Words.entry(id), do: Words.set(build, id, text) end)

          _ ->
            :ok
        end

        case m["asking"] do
          %{} = a ->
            # The asks are part of the countdown (ASKING-PLAN): off is its switch.
            if a["on"] == false, do: Autogenesis.Running.set_enabled(build, "arc", false, user_id)
            if is_list(a["off"]) and a["off"] != [], do: AutoChase.set(build, %{"off" => a["off"]})

          _ ->
            :ok
        end

        # A usual saved before ASKING-PLAN carried ONE chase line: it becomes
        # the host's words for the asks they have not written.
        with t when is_binary(t) <- m["chase"] do
          texts = m["words"] || %{}
          for id <- ~w(ask.early ask.halfway ask.last), not Map.has_key?(texts, id), do: Words.set(build, id, t)
        end

        Answers.adopt(build, m["answers"] || [])

        Autogenesis.Funnel.track("host_defaults_applied", %{
          user_id: user_id,
          build_id: build_id,
          props: %{"door" => to_string(door), "parts" => parts(m)}
        })

        :applied

      _ ->
        :none
    end
  rescue
    e ->
      Logger.error("MimiDefaults.apply failed for #{build_id}: #{Exception.message(e)}")
      :none
  end

  def apply(_, _, _), do: :none

  @doc "What a saved setup holds, in plain words for the jobs screen."
  def summary(nil), do: nil

  def summary(%{} = m) do
    handled = m |> Map.get("jobs", %{}) |> Enum.count(fn {_f, p} -> p == "handle" end)

    %{
      "handled" => handled,
      "words" => map_size(m["words"] || %{}) + if(m["chase"], do: 1, else: 0),
      "answers" => length(m["answers"] || []),
      "saved_at" => m["saved_at"]
    }
  end

  defp parts(m), do: [if(m["jobs"] != %{}, do: "jobs"), if(m["words"] != %{} or m["chase"], do: "words"), if(m["answers"] != [], do: "answers")] |> Enum.reject(&is_nil/1) |> Enum.join(",")

  defp user(id), do: Repo.get(User, id)

  defp put(user_id, value) do
    case user(user_id) do
      %User{} = u ->
        defaults = u.host_defaults || %{}
        next = if value, do: Map.put(defaults, "mimi", value), else: Map.delete(defaults, "mimi")
        u |> Ecto.Changeset.change(host_defaults: next) |> Repo.update()

      _ ->
        {:error, :no_user}
    end
  end
end
