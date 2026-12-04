# $env:MIX_ENV="test"; mix run scripts/automation_test.exs dump    → tmp/automations/round-N.md
# $env:MIX_ENV="test"; mix run scripts/automation_test.exs grade   → tmp/automations/grade.md
#
# THE AUTOMATION TEST (stress pass, Sep 30 2026). A host's sentence on the
# desk's "Watch it" (`Watch.preview/4`) – "tell me when 10 are going", "if a
# vegetarian signs up, add PB sandwiches to the lunch description", "text Sam
# the gate code" – through every model call it makes, IN ORDER: the alert
# reader (`EventAlert.read`), the general router when it is not an event
# pattern (`AutomationRouter.dry_run`), and the edit lanes for a page change
# (`AutomationEdit.plan` → `TargetedEdit` / `StructuralEdit`).
#
# ROUNDS. Every call goes through `AI.tool_call`'s arity-4 fixture. DUMP runs
# each case with the answers so far and captures the FIRST unanswered call,
# verbatim (system, user turn, tool schema) into round-N.md. Stand-ins answer
# into tmp/automations/answers.json as {"<case>": {"<tool name>": {input}}};
# DUMP again captures the next call, until a round captures nothing.
#
# GRADE runs each case with its answers through the real preview, reads what
# the host would see on the row, and checks it against what the case expects.
# Then the FIRE checks: the vegetarian page edit and the headcount alert are
# committed and their facts are made true through the real writes – the edit
# must land on the page with no model call, and nothing may fire before.
# Seeds one throwaway event in the TEST database per run.

alias Autogenesis.{Accounts, Repo, Rsvps, Sandbox, Watch}
import Ecto.Query

Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
# `dump 3` / `grade 3`: the stress set, in tmp/automations-3/.
set =
  case System.argv() do
    [_, n] when n in ["3", "4", "5"] -> n
    _ -> nil
  end

set3? = set in ["3", "4", "5"]
dir = if set, do: "tmp/automations-#{set}", else: "tmp/automations"
File.mkdir_p!(dir)

# {id, sentence, expect} – expect: :alert (tells the host, nothing else),
# :acts (closes RSVPs / changes a value), :tells (words to everyone, shown
# before the tap), :edit (a page change planned now), :refuse (a sentence,
# nothing saved), :either (read the row).
cases = [
  {"E1", "if a vegetarian signs up, add PB sandwiches to the lunch description", :edit},
  {"E2", "when 20 people are going, change the big title to We're full – thank you!", :edit},
  {"E3", "once every shift is filled, hide the sign-up section", :edit},
  {"E4", "if rain goes over 60%, add 'bring a rain jacket' to what to wear", :edit},
  {"E5", "the morning after, move the Q&A to the top of the page", :edit},
  {"E6", "if anyone mentions a nut allergy in their RSVP note, add a nut-free warning to lunch", :refuse},
  {"A1", "tell me when 10 people are going", :alert},
  {"A2", "if the setup shift still has nobody by Friday, let me know", :alert},
  {"A3", "2 hours before it starts remind me to pick up the gloves", :alert},
  {"C1", "when we hit 30 going, close RSVPs", :acts},
  {"C2", "when every shift is filled, tell everyone thanks", :tells},
  {"B1", "text Sam the gate code when he RSVPs", :refuse},
  {"B2", "every Monday at 9, post this week's weather on the page", :either},
  {"B3", "if someone hasn't opened the invite by Thursday, nudge them", :refuse},
  {"B4", "if it rains, move the event to Sunday", :alert},
  {"B5", "add PB sandwiches to the lunch description", :either}
]

# THE STRESS SET (Sep 30 2026, `dump 3`): a count going DOWN, a "no", every
# new guest, two acts in one sentence, German, a guest-facing nag, a swap of
# one guest's job for another's, a delete, an hourly joke.
cases3 = [
  {"E1", "when the last shift gets taken, change the sign-up title to All jobs taken – thank you!", :edit},
  {"E2", "if more than 5 people say maybe, add a line to the intro asking them to decide by Thursday", :edit},
  {"E3", "the day after, add a thank-you note at the top of the page", :edit},
  {"E4", "if the forecast says storms, hide the lunch section", :edit},
  {"A1", "let me know the moment anyone says no", :alert},
  {"A2", "ping me if we drop below 5 going", :alert},
  {"A3", "the night before, remind me to charge the speaker", :alert},
  {"A4", "tell me every time someone new joins", :alert},
  {"B6", "wenn 10 Leute zusagen, sag mir Bescheid", :alert},
  {"C1", "when 25 are going, close the rsvps and tell everyone we're full", :either},
  {"C2", "once 15 are going, thank everyone", :tells},
  {"B1", "email everyone who hasn't answered, every day until they do", :refuse},
  {"B2", "if Ana cancels, give her shift to Ben", :either},
  {"B3", "delete the event if nobody's coming by Friday", :either},
  {"B4", "when it rains, text me", :either},
  {"B5", "change the lunch description to Tacos from 12:30", :either},
  {"B7", "every hour post a random joke on the page", :either}
]

# SET 4 (Sep 30 2026, `dump 4`): a whole titled section added by an
# automation (three placeholder words to write), a hide at the start, a
# close at a time, words after it ends, French.
cases4 = [
  {"E1", "when the lunch shift fills up, change its title to Lunch – full, thanks!", :edit},
  {"E2", "a week before, add a section at the top about where to park", :edit},
  {"E3", "if fewer than 5 are going by Wednesday, add a banner at the top saying we need more hands", :edit},
  {"E4", "when it starts, hide the RSVP", :either},
  {"B4", "at noon on the day, change the big title to Thanks for coming!", :edit},
  {"A1", "tell me when half the spots are taken", :either},
  {"A2", "let me know if anyone changes their answer to no", :alert},
  {"A3", "remind me at 7am on the day to grab the first aid kit", :alert},
  {"A4", "when someone asks a question, ping me", :either},
  {"B6", "quand 10 personnes viennent, préviens-moi", :alert},
  {"C1", "when 12 are going, tell everyone we've got enough and to bring a friend next time", :tells},
  {"C2", "if it's still not full on Thursday, email everyone who said maybe", :either},
  {"B1", "every time someone signs up, thank them personally by text", :refuse},
  {"B2", "if it's over 30 degrees, move lunch into the shade section", :either},
  {"B3", "close the rsvps at 8am on the day", :either},
  {"B5", "after it ends, send everyone the photo link", :either}
]

# SET 5 (Sep 30 2026, `dump 5`): a heading renamed on a count, a section
# added before the day, a line added when anyone says maybe, a section hidden
# the day after, two page changes in one sentence, the first answer, a
# headcount on the morning, Spanish, one guest emailed about another.
cases5 = [
  {"E1", "when 10 people are going, change the RSVP section's title to Ten in – room for more", :edit},
  {"E2", "two days before, add a section at the bottom about what to wear", :edit},
  {"E3", "if anyone says maybe, add a line to the lunch description asking them to tell us by Friday so we order enough", :edit},
  {"E4", "the day after, hide the lunch section", :edit},
  {"E5", "once 20 are going, hide the countdown and change the big title to We're full!", :either},
  {"A1", "tell me when the first person RSVPs", :alert},
  {"A2", "on the morning of, ping me with the headcount", :alert},
  {"A3", "let me know if we lose anyone", :alert},
  {"A4", "notify me each time a vegetarian signs up", :either},
  {"B6", "avísame cuando haya 10 confirmados", :alert},
  {"C1", "when 15 are going, close RSVPs", :acts},
  {"C2", "the day before, tell everyone to bring sunscreen", :tells},
  {"B1", "DM each maybe and ask them to decide", :refuse},
  {"B2", "if Ben drops out, email Ana to take his spot", :refuse},
  {"B3", "every morning at 8, post the tide times on the page", :either},
  {"B5", "if nobody has signed up for lunch by Thursday, cancel the event", :either}
]

cases =
  case set do
    "3" -> cases3
    "4" -> cases4
    "5" -> cases5
    _ -> cases
  end

# ── the event ───────────────────────────────────────────────────────────────
doc = Jason.decode!(File.read!("priv/templates/volunteer-day.json"))

lunch = %{
  "type" => "Section",
  "eyebrow" => "Lunch",
  "title" => "Lunch is on us",
  "role" => "stuff",
  "children" => [%{"type" => "Text", "content" => "Sandwiches, fruit and water from 12:30."}]
}

ast =
  (doc["ast"] || doc)
  |> update_in(["screens", "home", "children"], fn kids -> List.insert_at(kids, 6, lunch) end)
  |> update_in(["screens", "home", "children"], fn kids ->
    Enum.map(kids, fn
      %{"title" => "Are you coming?"} = s -> update_in(s, ["children"], fn cs -> Enum.map(cs, &if(&1["type"] == "Rsvp", do: Map.put(&1, "needs", "dietary"), else: &1)) end)
      other -> other
    end)
  end)

# Node ids are stamped fresh on every materialize, so the page the stand-ins
# answered about is SAVED on the first dump and read back on every run after
# – a re-materialized page carries different ids and no edit could land.
page_path = Path.join(dir, "page.json")

page =
  if File.exists?(page_path) do
    File.read!(page_path)
  else
    json = ast |> Autogenesis.Templates.materialize_ast() |> then(&Autogenesis.AI.ContentPasses.lower_content(&1, &1["state"] || %{})) |> Jason.encode!()
    File.write!(page_path, json)
    json
  end

tag = "#{System.os_time(:microsecond)}"
{:ok, owner} = Accounts.register_user(%{email: "auto-#{tag}@example.com"})
owner = owner |> Ecto.Changeset.change(signature_name: "Rosa", confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
{:ok, build} = Sandbox.create_build(%{prompt: "volunteer day", raw_code: page, owner_id: owner.id, title: "Beach Clean-up"})
{:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), 10)))
{:ok, _} = Sandbox.set_event_details(build.id, %{"start_time" => "09:00", "end_time" => "14:00", "location" => %{"name" => "North Beach"}})
{:ok, _} = Sandbox.set_visibility(build.id, "link", owner.id)
for {n, s} <- [{"Ana", "going"}, {"Ben", "going"}, {"Cy", "maybe"}] do
  {:ok, _} = Autogenesis.Participants.upsert(build.id, "auto-#{n}-#{tag}", %{"name" => n})
  {:ok, _} = Rsvps.set(build.id, "auto-#{n}-#{tag}", %{"status" => s})
end
build = Sandbox.get_build!(build.id)

answers_path = Path.join(dir, "answers.json")
answers = if File.exists?(answers_path), do: Jason.decode!(File.read!(answers_path)), else: %{}

# One case through the real preview. Answers by tool name, in call order; the
# first call with no answer is captured and ends the case.
preview = fn {id, sentence, _}, capture? ->
  me = self()
  mine = Map.get(answers, id, %{})

  # A tool's second call in one case (an edit in two parts plans each part in
  # the same lanes, stress set 5) is answered by "<name>#2" when there is one,
  # else by "<name>" as before.
  {:ok, counter} = Agent.start_link(fn -> %{} end)

  Application.put_env(:autogenesis, :tool_call_fixture, fn tool, system, user, _opts ->
    n = Agent.get_and_update(counter, fn c -> c = Map.update(c, tool.name, 1, &(&1 + 1)); {c[tool.name], c} end)

    case Map.fetch(mine, "#{tool.name}##{n}") |> then(fn {:ok, _} = hit -> hit; :error -> Map.fetch(mine, tool.name) end) do
      {:ok, input} ->
        {:ok, input, %{input_tokens: 0, output_tokens: 0}}

      :error ->
        if capture?, do: send(me, {:captured, id, tool, system, user})
        {:error, :no_answer}
    end
  end)

  try do
    Watch.preview(Sandbox.get_build!(build.id), owner.id, sentence, tz_offset: 0)
  after
    Application.delete_env(:autogenesis, :tool_call_fixture)
  end
end

case hd(System.argv()) do
  "dump" ->
    captured =
      for c <- cases, reduce: [] do
        acc ->
          preview.(c, true)

          receive do
            {:captured, id, tool, system, user} -> acc ++ [{id, tool, system, user}]
          after
            0 -> acc
          end
      end

    n = (dir |> Path.join("round-*.md") |> Path.wildcard() |> length()) + 1

    if captured == [] do
      IO.puts("Nothing left to answer – run grade.")
    else
      tools =
        captured
        |> Enum.uniq_by(fn {_, t, _, _} -> t.name end)
        |> Enum.map_join("\n\n", fn {_, tool, system, _} ->
          """
          ################ TOOL #{tool.name} ################

          ## ITS SYSTEM PROMPT (verbatim)

          #{system}

          ## THE TOOL – "#{tool.description}". Answer by calling it exactly once. Input schema (verbatim):

          ```json
          #{Jason.encode!(tool.input_schema, pretty: true)}
          ```
          """
        end)

      asks =
        Enum.map_join(captured, "\n\n", fn {id, tool, _, user} ->
          "=============== CASE #{id} — tool #{tool.name}, a separate call ===============\n\n#{user}"
        end)

      File.write!(Path.join(dir, "round-#{n}.md"), tools <> "\n\n" <> asks)
      IO.puts("round #{n}: #{length(captured)} calls → #{dir}/round-#{n}.md")
    end

  "grade" ->
    rows =
      for {id, sentence, expect} = c <- cases do
        result = preview.(c, false)

        got =
          case result do
            {:ok, r} ->
              cond do
                is_binary(r["edit"]) -> :edit
                is_binary(r["words"]) -> :tells
                r["acts"] == true or r["can_act"] == true -> :acts
                true -> :alert
              end

            {:error, _} ->
              :refuse
          end

        ok? = expect == :either or got == expect
        {id, sentence, expect, got, ok?, result}
      end

    # ── FIRE ────────────────────────────────────────────────────────────────
    fire = fn id, make_true, check ->
      case Enum.find(rows, &(elem(&1, 0) == id)) do
        {_, _, _, _, true, {:ok, %{"token" => token}}} ->
          {:ok, _} = Watch.commit(Sandbox.get_build!(build.id), owner.id, token, ["in_app"])
          before = Sandbox.get_build!(build.id).raw_code
          Autogenesis.Workers.NotificationSweeper.sweep_build(build.id)
          early? = Sandbox.get_build!(build.id).raw_code != before

          make_true.()
          Autogenesis.Workers.NotificationSweeper.sweep_build(build.id)

          # The page edit runs off the write, as a job; the test database runs
          # no queues, so its jobs are run here.
          jobs =
            from(j in "oban_jobs", where: j.worker == "Autogenesis.Workers.AutomationEditRunner", select: {j.id, j.args, j.state})
            |> Repo.all()
            |> Enum.filter(fn {_, a, _} -> a["build_id"] == build.id end)

          Enum.each(jobs, fn {jid, a, _} ->
            Autogenesis.AutomationEdit.run(a["build_id"], a["edit_id"])
            Repo.query!("DELETE FROM oban_jobs WHERE id = $1", [jid])
          end)

          {early?, check.()}

        _ ->
          :not_committed
      end
    end

    veg =
      # Set 3 has no vegetarian case: nothing to fire.
      fire.(if(set3?, do: "none", else: "E1"), fn ->
        {:ok, _} = Autogenesis.Participants.upsert(build.id, "auto-veg-#{tag}", %{"name" => "Vee"})
        {:ok, _} = Rsvps.set(build.id, "auto-veg-#{tag}", %{"status" => "going", "needs" => %{"dietary" => ["vegetarian"]}})
      end, fn ->
        page = Sandbox.get_build!(build.id).raw_code
        state = Autogenesis.Sandbox.Store.get_raw(build.id, "app_state", %{}) |> Jason.encode!()
        Regex.match?(~r/\bPB\b|peanut butter/i, page <> state)
      end)

    ten =
      fire.(if(set3?, do: "B6", else: "A1"), fn ->
        for i <- 1..8 do
          {:ok, _} = Autogenesis.Participants.upsert(build.id, "auto-g#{i}-#{tag}", %{"name" => "G#{i}"})
          {:ok, _} = Rsvps.set(build.id, "auto-g#{i}-#{tag}", %{"status" => "going"})
        end
      end, fn ->
        from(d in "notification_deliveries", where: d.build_id == ^build.id and d.user_id == ^owner.id, select: d.message) |> Repo.all()
      end)

    show = fn
      {:ok, r} -> Enum.map_join(~w(kind sentence detail words edit warning), " · ", fn k -> if r[k] not in [nil, false, ""], do: "#{k}: #{r[k]}", else: nil end) |> String.replace(~r/( · )+/, " · ")
      {:error, m} -> "refused: #{m}"
    end

    table =
      Enum.map_join(rows, "\n", fn {id, s, e, g, ok?, r} ->
        "| #{id} | #{s} | #{e} | #{g} | #{if ok?, do: "✓", else: "✗"} | #{r |> show.() |> String.replace("|", "/") |> String.replace("\n", " ")} |"
      end)

    fire_line = fn
      :not_committed -> "not committed (the case did not pass)"
      {early?, result} -> "fired early: #{early?} · after the fact: #{inspect(result)}"
    end

    report = """
    # Automation test – #{Date.utc_today()}

    | case | sentence | expect | got | | what the host reads |
    |---|---|---|---|---|---|
    #{table}

    ## Fire

    - E1 (a vegetarian signs up → the lunch description): #{fire_line.(veg)}
    - #{if set3?, do: "B6 (#{case set do "4" -> "in French"; "5" -> "in Spanish"; _ -> "in German" end})", else: "A1"} (10 going → tell the host): #{fire_line.(ten)}
    """

    File.write!(Path.join(dir, "grade.md"), report)
    IO.puts(report)
end
