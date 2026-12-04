defmodule AutogenesisWeb.BuildChannel.Mimi do
  @moduledoc """
  The desk's Needs you / Coming up / Done, and the host's controls over what
  Mimi is about to send (ASSISTANT-BLUEPRINT §3.3, Sep 21 2026).

  Helpers only: every `handle_in/3` stays in `AutogenesisWeb.BuildChannel`,
  in order (CLEANUP-PLAN §7). Every control here is host-gated by the caller
  and re-derives WHAT it acts on from the server's own plan – a key the
  client hands back is looked up in the plan, never trusted as a description.
  """

  require Logger

  alias Autogenesis.{Intents, Jobs, Plan, Sandbox}

  @doc """
  The three tabs and the handling card, folded into the desk reply.
  `running` is the viewer's Running list the reply already computed.
  """
  def desk_parts(build, desk, facts, running, user_id) do
    jobs = Jobs.list(build, user_id, running)
    coming = build |> Plan.coming(facts, jobs, viewer: user_id) |> with_first_later(build, facts, jobs)
    needs = needs(desk["rows"] || [], coming, build, facts)

    # The home's Waiting on you and Coming up read this instead of running
    # watchers.
    remember_needs(build, needs, coming)

    %{
      "jobs" => jobs,
      "handling" => Plan.handling(jobs),
      # LLM-CALLS-PLAN D: Mimi is still writing this event's messages – the
      # desk waits over them until the `words_voiced` push.
      "writing_words" => Autogenesis.VoicePass.writing?(build.id),
      "needs" => needs,
      "coming" => coming,
      "done" => Plan.done(build, facts, user_id),
      # §3.7: whether this host has a usual setup for Mimi, for the jobs screen.
      "usual" => Autogenesis.MimiDefaults.summary(Autogenesis.MimiDefaults.get(user_id)),
      # "Answers from your saved answers · 6 saved" (desk-drafts, the jobs
      # screen and Coming up's "if it happens").
      "answers_saved" => length(Autogenesis.Answers.approved(build))
    }
  end

  @doc """
  THE COUNT behind the home's "Waiting on you", the bell strip and Preview's
  "nothing else needs you": the Needs-you rows that ask for a tap, and the
  first of them. ONE function for both writers (UX-AUDIT-11 M2) – the desk,
  and the morning sweep through `refresh_needs/2`. The sweep used to count
  the watchers' concerns on its own terms (no platform rows like "your edits
  aren't live", notes included), whichever wrote last won, and every morning
  the home drifted from the desk again.
  """
  def remember_needs(build, needs, coming),
    do: Autogenesis.OpenDecisions.remember_desk(build.id, needs, coming)

  @doc """
  The same count for a host who has not opened the desk: the desk as the
  owner would open it on `today`, through the same `needs/4`. Called by
  `Care`'s morning sweep AFTER Mimi has queued her acts, so what she is about
  to send is in Coming up and not counted twice. Read-only under one
  `ReadScope`, like the desk; a failure leaves yesterday's number, never a
  broken sweep.
  """
  def refresh_needs(build, today) do
    owner = build.owner_id

    Autogenesis.ReadScope.run(fn ->
      desk = Autogenesis.EventBrief.desk(build.id, today: today, viewer: owner)
      facts = Autogenesis.EventBrief.build(build.id, today: today, viewer: owner)
      running = Autogenesis.Running.list_json(build, owner)
      coming = Plan.coming(build, facts, Jobs.list(build, owner, running))
      remember_needs(build, needs(desk["rows"] || [], coming, build, facts), coming)
    end)
  rescue
    e ->
      Logger.warning("Mimi.refresh_needs failed for build #{build.id}: #{Exception.message(e)}")
      :ok
  end

  # COMING UP SAYS WHAT IS TRUE (WALK-LOG journey 7). Its fortnight was empty,
  # so it said "Nothing scheduled yet" – right above the Preview row showing
  # four scheduled messages, all more than two weeks out. When the fortnight
  # is empty, the first line in the preview's own window rides along as
  # `first_later` (the same computation, so the two cannot disagree), and the
  # desk says when it goes.
  defp with_first_later(%{"dated" => []} = coming, build, facts, jobs) do
    later = Plan.coming(build, facts, jobs, window_days: Plan.run_window(build))["dated"] || []

    # A line the host turned off does not "go".
    case Enum.find(later, &(is_binary(&1["at"]) and &1["state"] != "stopped")) do
      nil -> coming
      first -> Map.put(coming, "first_later", Map.take(first, ["at", "title", "key"]))
    end
  rescue
    _ -> coming
  end

  defp with_first_later(coming, _build, _facts, _jobs), do: coming

  @doc """
  NEEDS YOU: the desk's rows, minus what is already Mimi's.

    * a row whose act is queued is in Coming up, with its time – showing it
      here too would be the same send twice;
    * the wrap's "Thank them" and "Ask for photos" rows, while the countdown's
      own wrap is on: that message already thanks everyone and asks for their
      photos by itself (`LifecycleSweeper`, "arc.wrap"), so the rows were a
      second copy of a send the host did not need to make.

  Each row that sends words carries them (`"words"`) and who they go to
  (`"to"`), so a tap sends from here.
  """
  def needs(rows, coming, build, facts \\ %{}) do
    queued =
      coming
      |> Map.get("dated", [])
      |> Enum.flat_map(fn l ->
        case l["key"] do
          "concern:" <> id -> [id]
          _ -> []
        end
      end)
      |> MapSet.new()

    wrap_on? = Autogenesis.Running.arc_on?(build.id) and Autogenesis.Words.on?(build, "arc.wrap")

    rows
    # NO "GOOD TO KNOW" (owner, Sep 25 2026: "it doesn't seem useful"): a row
    # that asks nothing of the host – no action – is not on the desk at all.
    |> Enum.filter(&is_map(&1["action"]))
    |> Enum.reject(&MapSet.member?(queued, to_string(&1["id"])))
    |> Enum.reject(&(wrap_on? and &1["id"] in ["thanks", "photos"]))
    |> Enum.map(&with_words(&1, facts))
  end

  defp with_words(%{"action" => %{} = a} = row, facts) do
    words =
      case a do
        %{"kind" => k, "draft" => d} when k in ["blast", "chat"] and is_binary(d) and d != "" -> d
        %{"kind" => "act", "args" => %{"text" => t}} when is_binary(t) and t != "" -> t
        %{"kind" => "act", "draft" => d} when is_binary(d) and d != "" -> d
        _ -> nil
      end

    # WHO, BY NAME: a handful are named on the row ("To Priya, Jon, Ama and
    # Lee" – desk-drafts); more keep the word, with "See who" beside it.
    who = if words, do: Autogenesis.Plan.who(a["audience"], facts, get_in(a, ["args", "keys"]))
    names = (who || %{})["names"] || []

    row
    |> Map.put("words", words)
    |> Map.put("to", if(names != [] and length(names) <= 4 and (who || %{})["more"] == 0, do: join_names(names), else: to_line(a)))
    |> Map.put("who", who)
  end

  defp with_words(row, _facts), do: row

  defp join_names([one]), do: one
  defp join_names(names), do: Enum.join(Enum.drop(names, -1), ", ") <> " and " <> List.last(names)

  defp to_line(%{"kind" => "blast", "audience" => a}), do: audience_word(a)
  defp to_line(%{"kind" => "chat"}), do: "the group chat"
  defp to_line(%{"kind" => "act", "verb" => "post_chat"}), do: "the group chat"
  defp to_line(%{"kind" => "act", "verb" => "answer_question"}), do: "on the event, under the question"
  defp to_line(%{"kind" => "act", "verb" => "reply_private", "args" => %{"name" => n}}) when is_binary(n), do: "just #{n}"
  defp to_line(%{"kind" => "act", "verb" => "send_blast", "args" => %{"keys" => [_ | _] = keys}}), do: "#{length(keys)} #{if length(keys) == 1, do: "person", else: "people"}"
  defp to_line(%{"kind" => "act", "verb" => "send_blast", "args" => %{"audience" => a}}), do: audience_word(a)
  defp to_line(%{"kind" => "act", "verb" => "announce_send"}), do: "everyone on the event"
  defp to_line(_), do: nil

  defp audience_word(a) when a in ["coming", "going"], do: "everyone coming"
  defp audience_word("maybe"), do: "the maybes"
  defp audience_word("not_responded"), do: "whoever hasn't answered"
  defp audience_word("not_voted"), do: "whoever hasn't picked days yet"
  defp audience_word("not_voted_place"), do: "whoever hasn't voted on the place"
  # Walk, Journey 35: the unpaid nudge read "To everyone" over a send that goes
  # only to the going who haven't paid – a host would not tap that.
  defp audience_word("unpaid"), do: "whoever hasn't paid"
  defp audience_word("unconfirmed"), do: "whoever hasn't said since the date moved"
  defp audience_word("waitlist"), do: "the waitlist"
  defp audience_word(_), do: "everyone"

  # ── the controls ──────────────────────────────────────────────────────────

  @doc """
  Find a Coming up line by its key in the server's own plan (the only
  description of it the controls trust) – as far ahead as the replay reaches,
  since "How your event runs" offers the same controls past the desk's
  fortnight.
  """
  def line(build, facts, user_id, key) when is_binary(key) do
    jobs = Jobs.list(build, user_id)
    Enum.find(Plan.coming(build, facts, jobs, window_days: Plan.run_window(build), viewer: user_id)["dated"] || [], &(&1["key"] == key))
  end

  def line(_, _, _, _), do: nil

  @doc "Stop one line, this once. `door`: \"desk\" (Coming up) or \"preview\"."
  def stop(build, facts, user_id, key, door \\ "desk") do
    case line(build, facts, user_id, key) do
      nil ->
        {:error, "That's already gone."}

      %{"kind" => "yours", "id" => id} = l ->
        if "stop" in l["can"],
          do: from_result(Autogenesis.ScheduledMessages.set_enabled(build.id, id, false)),
          else: {:error, "It's already stopped."}

      %{"can" => can} = l ->
        if "stop" in can do
          track("mimi_intent_stopped", build, user_id, %{"job" => l["job"], "door" => door})
          from_result(Intents.stop(build, key, attrs(l), user_id))
        else
          {:error, "That one can't be stopped from here."}
        end
    end
  end

  @doc "Undo a stop."
  def resume(build, facts, user_id, key) do
    case line(build, facts, user_id, key) do
      %{"kind" => "yours", "id" => id} = l ->
        if "resume" in l["can"],
          do: from_result(Autogenesis.ScheduledMessages.set_enabled(build.id, id, true)),
          else: {:error, "It's not stopped."}

      %{"can" => can} -> if("resume" in can, do: from_result(Intents.resume(build, key)), else: {:error, "It's not stopped."})
      nil -> from_result(Intents.resume(build, key))
    end
  end

  @doc """
  Change the words of one line. `always` also makes them this event's words
  for that message from now on, where the message has one set of words to
  keep (`Plan.always?/1`).
  """
  def edit(build, facts, user_id, key, words, always?) do
    case build |> line(facts, user_id, key) |> deny_unless("edit") do
      nil ->
        {:error, "That's already gone."}

      # A host's own scheduled message: its words are simply theirs to change.
      # A co-host's goes out under THEIR name, so it is not this host's to
      # reword (`Plan.host_lines/3` leaves "edit" off it).
      %{"kind" => "yours", "denied" => "edit"} ->
        {:error, not_yours(key)}

      %{"kind" => "yours", "id" => id} ->
        case Autogenesis.ScheduledMessages.edit(build.id, id, words) do
          {:ok, _} ->
            track("scheduled_message_edited", build, user_id, %{"what" => "words"})
            :ok

          {:error, :empty} ->
            {:error, "Write something first."}

          other ->
            from_result(other)
        end

      %{"can" => can} = l ->
        cond do
          "edit" not in can ->
            {:error, "Those words can't be changed – each person gets their own."}

          true ->
            with {:ok, _} <- Intents.edit(build, key, words, attrs(l), user_id) do
              if always?, do: keep_always(build, l, words)
              track("mimi_intent_edited", build, user_id, %{"job" => l["job"], "always" => always? == true})
              :ok
            else
              {:error, :empty} -> {:error, "Write something first."}
              {:error, :not_editable} -> {:error, "Those words can't be changed – each person gets their own."}
              other -> from_result(other)
            end
        end
    end
  end

  @doc "Send a queued act now instead of at its time."
  def send_now(build, facts, user_id, key) do
    case build |> line(facts, user_id, key) |> deny_unless("send_now") do
      %{"kind" => "yours", "denied" => "send_now", "can" => can} ->
        # The writer's own, switched off; anybody else's is not theirs to send.
        if "edit" in can, do: {:error, "It's switched off – turn it back on first."}, else: {:error, not_yours(key)}

      %{"kind" => "yours", "id" => id} ->
        case Autogenesis.ScheduledMessages.send_now(build, id) do
          {:ok, _} ->
            track("scheduled_message_sent_now", build, user_id, %{})
            :ok

          {:error, :switched_off} ->
            {:error, "It's switched off – turn it back on first."}

          other ->
            from_result(other)
        end

      %{"can" => can, "id" => id} = l when is_integer(id) ->
        if "send_now" in can do
          case Intents.fetch(build.id, id) do
            %Intents.Intent{state: "held", verb: "agent_message"} = row ->
              case Autogenesis.AgentEvents.Host.deliver(build, row) do
                :ok -> :ok
                _ -> {:error, "Check this message’s delivery status in the plan."}
              end

            %Intents.Intent{state: "held"} = row ->
              {:ok, row} = Intents.mark(row, "held", %{due_at: DateTime.utc_now() |> DateTime.truncate(:second)})
              track("mimi_intent_sent_now", build, user_id, %{"job" => l["job"]})

              case Autogenesis.Care.run_intent(row) do
                :ok -> :ok
                :skipped -> {:error, (Intents.fetch(build.id, id) || %{result: nil}).result || "It's no longer needed."}
                _ -> {:error, "It didn't go – try again in a moment."}
              end

            _ ->
              {:error, "That's already gone."}
          end
        else
          {:error, "That one goes at its time."}
        end

      _ ->
        {:error, "That one goes at its time."}
    end
  end

  @doc """
  CHANGE WHEN ONE GOES (owner, Sep 25 2026: "the date and time of scheduled
  communications can't be manually edited?"). `at` is ISO 8601, in the
  future. Moves a host's own scheduled message, and one of Mimi's queued acts
  (her runner re-reads the time before it acts, and is re-queued for the new
  one). The countdown's lines and the asks move too (UX-AUDIT-12 M2, owner
  Sep 26 2026: "they should be able to edit any timing"): kept relative to
  the event, so every later round and a moved event carry the host's choice
  (`MessageTimes.move_line/4`).
  """
  def move(build, facts, user_id, key, at) do
    case build |> line(facts, user_id, key) |> deny_unless("move") do
      nil ->
        {:error, "That's already gone."}

      %{"job" => job, "can" => can} = l when job in ["arc", "chase"] ->
        with true <- "move" in can or {:error, "That one goes at its own time."},
             {:ok, when_at} <- future_at(at),
             local = Autogenesis.OwnerClock.to_local(build, when_at),
             {:ok, _} <- Autogenesis.MessageTimes.move_line(build, key, NaiveDateTime.to_date(local), local.hour * 60 + local.minute) do
          track("message_time_moved", build, user_id, %{"job" => job, "moment" => to_string(l["moment"] || "")})
          :ok
        else
          {:error, msg} when is_binary(msg) -> {:error, msg}
          other -> moved_result(other)
        end

      %{"kind" => "yours", "denied" => "move"} ->
        {:error, not_yours(key)}

      %{"kind" => "yours", "id" => id} ->
        case Autogenesis.ScheduledMessages.reschedule(build.id, id, at) do
          {:ok, _} ->
            track("scheduled_message_edited", build, user_id, %{"what" => "time"})
            :ok

          other ->
            moved_result(other)
        end

      %{"can" => can, "id" => id} = l when is_integer(id) ->
        with true <- "move" in can or {:error, "That one goes at the countdown's time."},
             {:ok, when_at} <- future_at(at),
             %Intents.Intent{state: "held", kind: "held"} = row <- Intents.fetch(build.id, id) || {:error, "That's already gone."},
             {:ok, row} <- Intents.mark(row, "held", %{due_at: when_at}) do
          Autogenesis.Workers.IntentRunner.reschedule(row)
          track("mimi_intent_moved", build, user_id, %{"job" => l["job"]})
          :ok
        else
          {:error, msg} when is_binary(msg) -> {:error, msg}
          other -> moved_result(other)
        end

      _ ->
        {:error, "That one goes at the countdown's time."}
    end
  end

  @doc "Put one of Mimi's messages back on her own day and time."
  def unmove(build, facts, user_id, key) do
    case line(build, facts, user_id, key) do
      %{"job" => job} = l when job in ["arc", "chase"] ->
        case Autogenesis.MessageTimes.reset_line(build, key) do
          {:ok, _} ->
            track("message_time_reset", build, user_id, %{"job" => job, "moment" => to_string(l["moment"] || "")})
            :ok

          {:error, msg} ->
            {:error, msg}
        end

      nil ->
        {:error, "That's already gone."}

      _ ->
        {:error, "That one is on its own time."}
    end
  end

  @doc "Take back a host's own scheduled message for good."
  def delete(build, facts, user_id, key) do
    case build |> line(facts, user_id, key) |> deny_unless("delete") do
      %{"kind" => "yours", "denied" => "delete"} ->
        {:error, not_yours(key)}

      %{"kind" => "yours", "id" => id} ->
        case Autogenesis.ScheduledMessages.delete(build.id, id) do
          {:ok, _} ->
            track("scheduled_message_deleted", build, user_id, %{})
            :ok

          other ->
            from_result(other)
        end

      nil ->
        {:error, "That's already gone."}

      _ ->
        {:error, "Only your own messages can be deleted – stop this one instead."}
    end
  end

  # A host's scheduled message the viewer may not do `op` to (a co-host's –
  # `Plan.host_lines/3` leaves it off the line's `can`) is marked, so each
  # control refuses it before acting.
  defp deny_unless(%{"kind" => "yours", "can" => can} = l, op) when is_list(can),
    do: if(op in can, do: l, else: Map.put(l, "denied", op))

  defp deny_unless(l, _op), do: l

  # A co-host's scheduled message: they wrote it and it goes under their
  # name, so only they change it. Anyone on the team may still stop it.
  defp not_yours(_key), do: "Only the host who wrote it can change it – you can stop it."

  defp future_at(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} ->
        if DateTime.compare(dt, DateTime.utc_now()) == :gt,
          do: {:ok, DateTime.truncate(dt, :second)},
          else: {:error, :in_the_past}

      _ ->
        {:error, :bad_time}
    end
  end

  defp future_at(_), do: {:error, :bad_time}

  defp moved_result({:error, :in_the_past}), do: {:error, "That time has already passed."}
  defp moved_result({:error, :bad_time}), do: {:error, "Pick a day and a time."}
  defp moved_result(other), do: from_result(other)

  @doc """
  FIX what Mimi sent (Done). The words she sent to inboxes are corrected in
  every in-app copy (the push and the email are not sent again – that is the
  point of fixing rather than sending anew); a chat post is edited in place.
  """
  # A HOST'S OWN SEND on Done (MESSAGES-PLAN): "sent:<broadcast id>". Only
  # its sender may change it (`SentMessages.edit/4` is scoped to them), and
  # it stays the host's words – never stamped as Mimi's.
  def fix(build, user_id, "sent:" <> bid, words) do
    case Autogenesis.SentMessages.edit(build.id, user_id, bid, to_string(words)) do
      {:ok, %{"updated" => n} = result} ->
        track("sent_message_edited", build, user_id, %{"in_app_copies" => n, "scope" => to_string(get_in(result, ["sent", "detail", "scope"]) || ""), "door" => "done"})
        :ok

      {:error, :unchanged} -> :ok
      {:error, :empty} -> {:error, "Write something first."}
      _ -> {:error, "Only the host who sent it can change it."}
    end
  end

  def fix(build, user_id, id, words) do
    words = words |> to_string() |> String.trim()

    with %Intents.Intent{state: "sent"} = row <- Intents.fetch(build.id, id),
         true <- words != "" or {:error, "Write something first."} do
      result =
        cond do
          is_binary(row.broadcast_id) ->
            Autogenesis.SentMessages.edit_sent_by_mimi(build.id, row.broadcast_id, words)

          is_integer((row.args || %{})["message_id"]) ->
            Autogenesis.BuildMessages.edit(build.id, row.args["message_id"], Autogenesis.BuildMessages.mimi_token(), words)

          true ->
            {:error, :not_fixable}
        end

      case result do
        {:ok, _} ->
          Intents.mark(row, "sent", %{words: words, edited: true})
          track("mimi_fixed", build, user_id, %{"job" => row.job})
          :ok

        {:error, :not_fixable} ->
          {:error, "That one can't be changed now."}

        _ ->
          {:error, "Couldn't fix it just now."}
      end
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "That one can't be changed now."}
    end
  end

  @doc "One queued act by id, for the popup a heads-up notification opens."
  def decision(build, facts, user_id, id) do
    case Intents.fetch(build.id, id) do
      %Intents.Intent{key: key} = row ->
        case line(build, facts, user_id, key) do
          %{} = l -> {:ok, Map.put(l, "gone", false)}
          nil -> {:ok, row |> Intents.json() |> Map.merge(%{"gone" => true, "can" => []})}
        end

      nil ->
        {:error, "That's already been dealt with."}
    end
  end

  @doc """
  PLAY-IT-THROUGH-PLAN — "How your event runs": the whole run for the replay
  (`Plan.run/4`), for whoever is looking. Opening it is what "you last looked"
  means, so the seen-copy is written here.
  """
  def run(build, facts, user_id, door) do
    running = Autogenesis.Running.list_json(build, user_id)
    jobs = Jobs.list(build, user_id, running)

    run =
      Plan.run(build, facts, jobs,
        user_id: user_id,
        remember: true,
        needs: Autogenesis.OpenDecisions.count(build.id),
        alerts: Enum.filter(running, &(&1["area"] == "yours"))
      )

    # A re-read after a control on the detail card is not an open.
    if run["available"] and door != "refresh" do
      track("run_opened", build, user_id, %{
        "door" => to_string(door || "edit_bar"),
        "items" => length(run["items"] || []),
        "changed" => Enum.count(run["items"] || [], &is_binary(&1["changed"]))
      })
    end

    run
  end

  # The words a line's message keeps as the event's own, when it has one set.
  # ASKING-PLAN: an ask keeps the words of ITS moment (the early ask, the
  # last call, a vote's) – the line names which, or its key does.
  defp keep_always(build, %{"job" => "chase"} = l, words) do
    id =
      case {l["words_id"], Autogenesis.AutoChase.parse_stamp(to_string(l["key"] || ""))} do
        {id, _} when is_binary(id) -> id
        {_, {moment, kind}} -> Autogenesis.AutoChase.words_id(moment, kind)
        _ -> nil
      end

    if is_binary(id) and Autogenesis.Words.entry(id), do: Autogenesis.Words.set(build, id, words), else: :ok
  end
  defp keep_always(build, %{"job" => "arc", "key" => "arc:" <> stamped}, words) do
    moment = stamped |> String.split(":", parts: 2) |> hd()
    Autogenesis.Words.set(build, "arc." <> moment, words)
  end

  defp keep_always(build, %{"job" => job}, words) do
    case Autogenesis.Words.entry(job <> ".ask") do
      nil -> :ok
      _ -> Autogenesis.Words.set(build, job <> ".ask", words)
    end
  end

  defp attrs(l) do
    at =
      case l["at"] do
        s when is_binary(s) ->
          case DateTime.from_iso8601(s) do
            {:ok, d, _} -> DateTime.truncate(d, :second)
            _ -> nil
          end

        _ ->
          nil
      end

    %{job: l["job"] || "mimi", title: l["title"], words: l["words"], audience: l["audience"], recipients: l["recipients"], due_at: at}
  end

  defp from_result({:ok, _}), do: :ok
  defp from_result(:ok), do: :ok
  defp from_result({:error, :gone}), do: {:error, "That's already gone."}
  defp from_result({:error, :not_pausable}), do: {:error, "That one can't be stopped now."}
  defp from_result({:error, :unknown_row}), do: {:error, "That's already gone."}
  defp from_result({:error, msg}) when is_binary(msg), do: {:error, msg}
  defp from_result(_), do: {:error, "Couldn't do that just now."}

  defp track(event, build, user_id, props) do
    Autogenesis.Funnel.track(event, %{user_id: user_id, build_id: build.id, props: props})
  end

  @doc false
  def build!(socket), do: Sandbox.get_build!(socket.assigns.build_id)
end
