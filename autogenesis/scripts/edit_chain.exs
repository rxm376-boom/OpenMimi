# $env:MIX_ENV="test"; mix run scripts/edit_chain.exs init   → a fresh event, step 1
# $env:MIX_ENV="test"; mix run scripts/edit_chain.exs next   → runs on; stops at a model call
#
# THE EDIT-CHAIN TEST (stress pass, Sep 30 2026). The lane and route tests
# ask ONE thing of a fresh page. A host asks many things of one live event –
# with their own hand edits between, an Undo, guests' answers and dishes
# already on it – and then presses Save. This walks that, one event, in
# order, through the REAL ask pipeline (`Builds.run_evolution/3`, draft mode,
# with an ask token) and the REAL Save (the channel's `publish_draft`).
#
# ONE PERSISTENT EVENT. State lives in tmp/edit-chain/state.json (the build,
# the step, each step's ask token). `next` resumes at the current step. Every
# model call goes through `AI.tool_call`'s fixture: an answered call (in
# tmp/edit-chain/answers.json as {"<step>": {"<tool name>": {input}}}) is
# replayed; the first unanswered one is written to tmp/edit-chain/call.md and
# the run stops there, before anything is changed – a stand-in answers it and
# runs `next` again. A full rewrite (no tool call) is recorded and skipped.
#
# After every step it checks, against the live event and the draft: the
# guests' answers and dishes are untouched, the host's own hand edit is still
# there (until an ask changes that very title), nothing the ask did not name
# moved, and the reply says what happened. The log is tmp/edit-chain/log.md.

alias Autogenesis.{Builds, Collections, Repo, Rsvps, Sandbox, StructuralEdit}
alias Autogenesis.Builds.Draft

Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
# `init 3` / `next 3`: the stress chain, in tmp/edit-chain-3/.
set =
  case System.argv() do
    [_, n] when n in ["3", "4", "5"] -> n
    _ -> nil
  end

dir = if set, do: "tmp/edit-chain-#{set}", else: "tmp/edit-chain"
File.mkdir_p!(dir)
state_path = Path.join(dir, "state.json")
answers_path = Path.join(dir, "answers.json")
log_path = Path.join(dir, "log.md")

# SAVE, THROUGH THE REAL CHANNEL. Phoenix's channel helpers run only inside
# an ExUnit test process, so the press is one test, run here and waited on;
# its result comes back through the application env.
ExUnit.start(autorun: false)

defmodule Chain.Save do
  def press(build_id, owner_id) do
    Application.put_env(:autogenesis, :chain_save, {build_id, owner_id})
    Application.delete_env(:autogenesis, :chain_save_result)
    ExUnit.run()
    Application.get_env(:autogenesis, :chain_save_result, {:did_not_run, nil})
  end
end

defmodule Chain.SaveTest do
  use ExUnit.Case
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  test "press Save" do
    {build_id, owner_id} = Application.fetch_env!(:autogenesis, :chain_save)

    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner_id}", %{user_id: owner_id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build_id}", %{})

    ref = push(socket, "publish_draft", %{})

    result =
      receive do
        %Phoenix.Socket.Reply{ref: ^ref, status: status, payload: payload} -> {status, payload}
      after
        30_000 -> {:timeout, nil}
      end

    Application.put_env(:autogenesis, :chain_save_result, result)
  end
end

# {step, what} – what: {:ask, prompt} | {:hand_title, from, to} | {:undo, step} | :save
steps = [
  {"1", {:ask, "make the intro sound warmer and shorter"}},
  {"2", {:hand_title, "What are you bringing?", "Bring something you love"}},
  {"3", {:ask, "move the menu above the bring list"}},
  {"4", {:ask, "add a carpool sign-up after the bring list"}},
  {"5", {:undo, "4"}},
  {"6", {:ask, "make it look autumnal – burnt orange and cream"}},
  {"7", {:ask, "change the date to the 28th"}},
  {"8", {:ask, "the bring list heading should say Bring a dish"}},
  {"9", :save}
]

# THE STRESS CHAIN (Sep 30 2026, `init 3`): an ask that rewrites the very
# title the host just edited by hand, then Undo of it; the whole page into
# Spanish over the host's own words; two facts in one ask; two lanes in one
# ask, then Undo of both; a look; Save.
steps3 = [
  {"1", {:ask, "rename the menu section to What we're cooking"}},
  {"2", {:hand_title, "What are you bringing?", "Bring a thing"}},
  {"3", {:ask, "the bring list heading should say Potluck sign-up"}},
  {"4", {:undo, "3"}},
  {"5", {:ask, "put the whole page in Spanish"}},
  {"6", {:ask, "move it to 7pm and cap it at 15 people"}},
  {"7", {:ask, "remove the countdown and add a playlist section at the end"}},
  {"8", {:undo, "7"}},
  {"9", {:ask, "make it look like a cozy cabin – dark wood and cream"}},
  {"10", :save}
]

# SET 4 (Sep 30 2026, `init 4`): today's fixes end to end – the ask that
# spent a real $0.83 on the rewrite (now a small change and an add), a look
# beside an add, the words lane over a hand edit, a block rebuilt then
# undone, two facts in one sentence, Save.
steps4 = [
  {"1", {:ask, "remove the countdown and add a playlist section at the end"}},
  {"2", {:hand_title, "What are you bringing?", "Bring a thing"}},
  {"3", {:ask, "make the whole page sound cosier"}},
  {"4", {:ask, "show the menu as a grid of cards"}},
  {"5", {:undo, "4"}},
  {"6", {:ask, "move it to the 5th of december and cap it at 12"}},
  {"7", {:ask, "make it look like a cozy cabin and add a spot for coat drop-off"}},
  {"8", :save}
]

# SET 5 (Sep 30 2026, `init 5`): two small changes in two lanes in one ask
# (a rename and a look), two adds in one (one the palette's ready poll),
# three facts in one sentence, the host's hand edit then an ask over it and
# its Undo, a hide, the whole page into French over the host's own words,
# Save.
steps5 = [
  {"1", {:ask, "rename 'The menu' to 'On the table' and make it feel like a harvest festival"}},
  {"2", {:hand_title, "What are you bringing?", "Bring your best"}},
  {"3", {:ask, "add a poll for which pie we have, and a note about parking on Elm St"}},
  {"4", {:ask, "move it to 7pm on the 22nd and make it invite only"}},
  {"5", {:ask, "the bring list heading should say Bring a dish"}},
  {"6", {:undo, "5"}},
  {"7", {:ask, "hide the countdown"}},
  {"8", {:ask, "translate everything into French"}},
  {"9", :save}
]

steps =
  case set do
    "3" -> steps3
    "4" -> steps4
    "5" -> steps5
    _ -> steps
  end

read_json = fn p, default -> if File.exists?(p), do: Jason.decode!(File.read!(p)), else: default end
log = fn line -> File.write!(log_path, line <> "\n", [:append]); IO.puts(line) end

# ── the event's words, as the host reads them ──────────────────────────────
words_of = fn ast ->
  state = ast["state"] || %{}

  ast
  |> StructuralEdit.node_index()
  |> Map.new(fn e ->
    label =
      case e["label"] do
        "$state." <> k -> to_string(state[k] || e["label"])
        l -> to_string(l)
      end

    {e["nid"], "#{e["type"]}: #{label}"}
  end)
end

guest_data = fn build_id ->
  dishes = Collections.list(build_id, "dishes") |> length()
  rsvps = Rsvps.list(build_id) |> length()
  %{"dishes" => dishes, "rsvps" => rsvps}
end

case hd(System.argv()) do
  "init" ->
    # The page the answers were given about is KEPT (node ids are stamped
    # fresh on every materialize); only the run's own files start over.
    page_path = Path.join(dir, "page.json")
    for f <- ~w(state.json log.md call.md), do: File.rm(Path.join(dir, f))

    ast =
      if File.exists?(page_path) do
        Jason.decode!(File.read!(page_path))
      else
        doc = Jason.decode!(File.read!("priv/templates/potluck.json"))
        a = Autogenesis.Templates.materialize_ast(doc["ast"] || doc)
        File.write!(page_path, Jason.encode!(a))
        a
      end

    tag = "#{System.os_time(:microsecond)}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "chain-#{tag}@example.com"})
    owner = owner |> Ecto.Changeset.change(signature_name: "Maya", confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
    {:ok, build} = Sandbox.create_build(%{prompt: "friendsgiving potluck", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Friendsgiving"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", "2026-11-21")
    {:ok, _} = Sandbox.set_event_details(build.id, %{"start_time" => "18:30", "location" => %{"name" => "Maya's place"}})
    {:ok, _} = Sandbox.set_visibility(build.id, "link", owner.id)

    for {n, s} <- [{"Ana", "going"}, {"Ben", "going"}, {"Cy", "maybe"}] do
      {:ok, _} = Autogenesis.Participants.upsert(build.id, "chain-#{n}-#{tag}", %{"name" => n})
      {:ok, _} = Rsvps.set(build.id, "chain-#{n}-#{tag}", %{"status" => s})
    end

    :ok = Collections.insert(build.id, "dishes", %{"id" => "d1", "course_id" => "mains", "name" => "Ana", "user_id" => "chain-Ana-#{tag}", "dish" => "Roast squash"})
    :ok = Collections.insert(build.id, "dishes", %{"id" => "d2", "course_id" => "desserts", "name" => "Ben", "user_id" => "chain-Ben-#{tag}", "dish" => "Pecan pie"})

    Draft.start(build.id)
    File.write!(state_path, Jason.encode!(%{"build_id" => build.id, "owner_id" => owner.id, "step" => 0, "tokens" => %{}, "data" => guest_data.(build.id)}))
    File.write!(log_path, "# Edit chain – #{Date.utc_today()}\n\nEvent #{build.id}: Friendsgiving (potluck), 3 answers, 2 dishes.\n\n")
    IO.puts("ready – run next")

  "next" ->
    st = read_json.(state_path, nil) || raise "run init first"
    answers = read_json.(answers_path, %{})
    build_id = st["build_id"]
    owner_id = st["owner_id"]
    Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build_id}")

    # A draft carries its own page only after its first edit; until then it
    # is the live one.
    # THE QUEUES DO NOT RUN in the test database: an add, an automation's
    # edit and a Save's page publish are jobs. Each step's jobs for this event
    # are run here, inside the step's fixture, so their model calls are
    # answered or captured like any other.
    drain = fn build_id ->
      import Ecto.Query

      workers = ~w(Autogenesis.Workers.BuildRunner Autogenesis.Workers.AdditionRunner Autogenesis.Workers.AutomationEditRunner)

      from(j in "oban_jobs", where: j.worker in ^workers and j.state in ["available", "scheduled"], select: {j.id, j.worker, j.args}, order_by: j.id)
      |> Repo.all()
      |> Enum.filter(fn {_, _, a} -> a["build_id"] == build_id end)
      |> Enum.each(fn {jid, worker, a} ->
        Repo.query!("DELETE FROM oban_jobs WHERE id = $1", [jid])
        Module.concat([worker]).perform(%Oban.Job{id: jid, args: a, attempt: 1, max_attempts: 1})
      end)
    end

    draft_ast = fn -> (Draft.ast_json(Draft.get(build_id)) || Sandbox.get_build!(build_id).raw_code) |> Jason.decode!() end

    loop = fn loop, st ->
      case Enum.at(steps, st["step"]) do
        nil ->
          log.("\nDone.")
          File.write!(state_path, Jason.encode!(st))

        {id, what} ->
          before = draft_ast.()
          mine = Map.get(answers, id, %{})

          # Two adds in one step both call the add lane: "<name>#2" answers a
          # tool's second call when there is one, else "<name>" answers every
          # call (stress set 5 – both adds got the poll otherwise).
          {:ok, counter} = Agent.start_link(fn -> %{} end)

          Application.put_env(:autogenesis, :tool_call_fixture, fn tool, system, user, _opts ->
            n = Agent.get_and_update(counter, fn c -> c = Map.update(c, tool.name, 1, &(&1 + 1)); {c[tool.name], c} end)

            case Map.fetch(mine, "#{tool.name}##{n}") |> then(fn {:ok, _} = hit -> hit; :error -> Map.fetch(mine, tool.name) end) do
              {:ok, input} -> {:ok, input, %{input_tokens: 0, output_tokens: 0}}
              :error -> throw({:call, tool, system, user})
            end
          end)

          outcome =
            try do
              case what do
                # A FULL REWRITE is not a tool call: it goes to the live
                # provider, past the fixture (Sep 30 2026 – a stress step spent
                # a real $0.83 call that way). Recorded, never run.
                {:ask, prompt} when is_map_key(mine, "intake_decision") and
                                      :erlang.map_get("edit_scope", :erlang.map_get("intake_decision", mine)) in ["full", "rehaul"] ->
                  {:skipped_full, prompt}

                {:ask, prompt} ->
                  token = "chain-#{id}-#{System.unique_integer([:positive])}"

                  :ok =
                    Builds.run_evolution(
                      %{"build_id" => build_id, "prompt" => prompt, "draft" => true, "audience" => "internal", "ask" => token, "actor_id" => owner_id},
                      1,
                      1
                    )

                  reply =
                    receive do
                      {:ask_reply, _, payload} -> payload
                    after
                      3_000 -> %{"lines" => ["(no reply)"]}
                    end

                  {:asked, prompt, token, reply}

                {:hand_title, from, to} ->
                  key =
                    Enum.find_value(before["state"] || %{}, fn {k, v} -> if v == from and String.starts_with?(k, "_c"), do: k end) ||
                      raise "no word slot holds #{inspect(from)}"

                  Draft.put_override(build_id, key, to)
                  {:hand, key, to}

                {:undo, of} ->
                  {:undo, of, Draft.undo_ask(build_id, st["tokens"][of])}

                :save ->
                  {:save, Chain.Save.press(build_id, owner_id)}
              end
              |> tap(fn _ -> drain.(build_id) end)
            catch
              {:call, tool, system, user} ->
                File.write!(Path.join(dir, "call.md"), """
                # STEP #{id} – tool #{tool.name}

                ## THE SYSTEM PROMPT (verbatim)

                #{system}

                ## THE TOOL – "#{tool.description}". Answer by calling it exactly once. Input schema (verbatim):

                ```json
                #{Jason.encode!(tool.input_schema, pretty: true)}
                ```

                ## THE USER MESSAGE (verbatim)

                #{user}
                """)

                {:needs, id, tool.name}
            after
              Application.delete_env(:autogenesis, :tool_call_fixture)
            end

          case outcome do
            {:needs, id, tool} ->
              File.write!(state_path, Jason.encode!(st))
              IO.puts("CALL step #{id} tool #{tool} → #{dir}/call.md; answer into answers.json under \"#{id}\" → \"#{tool}\", then run next")

            done ->
              after_ast = draft_ast.()
              b = words_of.(before)
              a = words_of.(after_ast)
              added = for {nid, w} <- a, not Map.has_key?(b, nid), do: w
              gone = for {nid, w} <- b, not Map.has_key?(a, nid), do: w
              reworded = for {nid, w} <- a, Map.has_key?(b, nid), b[nid] != w, do: "#{b[nid]} → #{w}"
              data = guest_data.(build_id)
              overrides = (Draft.get(build_id) || %{}) |> Map.get("state_overrides", %{})

              {head, st} =
                case done do
                  {:asked, p, token, reply} ->
                    {"**#{id}. Ask:** #{p}\n- reply (#{reply["status"]}): #{Enum.join(reply["lines"] || [], " / ")}", put_in(st, ["tokens", id], token)}

                  {:skipped_full, p} ->
                    {"**#{id}. Ask:** #{p}\n- routed to the FULL REWRITE (a live model call) – recorded, not run", st}

                  {:hand, key, to} ->
                    {"**#{id}. Hand edit:** #{key} → #{inspect(to)}", st}

                  {:undo, of, res} ->
                    {"**#{id}. Undo of step #{of}:** #{inspect(res |> then(fn {:ok, _, k} -> {:ok, k}; o -> o end))}", st}

                  {:save, res} ->
                    live = Sandbox.get_build!(build_id)
                    {"**#{id}. Save:** #{inspect(elem(res, 0))} · live date #{live.lifecycle_param} · live page words now: #{live.raw_code |> Jason.decode!() |> words_of.() |> map_size()} blocks", st}
                end

              log.("\n" <> head)
              log.("- added: #{inspect(added)}")
              log.("- removed: #{inspect(gone)}")
              log.("- reworded: #{inspect(reworded)}")
              log.("- host's word overrides now: #{inspect(overrides)}")
              log.("- guests' data: #{inspect(data)}#{if data != st["data"], do: "  ⚠ CHANGED from #{inspect(st["data"])}", else: ""}")

              loop.(loop, Map.put(st, "step", st["step"] + 1))
          end
      end
    end

    loop.(loop, st)
end
