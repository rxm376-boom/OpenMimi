# $env:MIX_ENV="test"; mix run scripts/time_travel.exs   → tmp/time-travel/report.md
#
# THE TIME-TRAVEL TEST (stress pass, Sep 30 2026). One event, one guest of
# every kind DELIVERY-MATRIX.md distinguishes, walked through its life – a
# week out (twice, for doubles), the host moving the day and telling
# everyone, the day before, the day of, a chat message, a blast, the day
# after – and EVERYTHING that leaves the platform is caught on its way out:
#
#   * every email (`Autogenesis.Mailer.deliver`),
#   * every push (`Autogenesis.Push.notify/4`) and every push held for quiet
#     hours (`Workers.HeldPush.hold`),
#   * every in-app Alert (`notification_deliveries` rows).
#
# Caught by an Erlang call trace on ALL processes, so a send made from a Task
# or a worker is caught the same as one made here. Nothing is stubbed: the
# real countdown (`LifecycleSweeper.sweep_dated/2`, which takes the clock),
# the real notice (`Announce.send_notice/1`), the real chat delivery and the
# real blast. The countdown runs on a moved clock; the rest runs now.
#
# The report lists who heard what, by which channel, per phase, then checks
# each line against DELIVERY-MATRIX.md and prints every breach. Exits 1 on a
# breach. It seeds one throwaway event in the TEST database.

import Ecto.Query
alias Autogenesis.{Accounts, Announce, BuildMessages, ChatDelivery, Participants, Repo, Rsvps, Sandbox}
alias Autogenesis.Workers.LifecycleSweeper

Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
# `mix run scripts/time_travel.exs 3` – the stress walk (Sep 30 2026): a
# guest turns to "no", the host calls it off, the countdown's day comes while
# it is off, it is back on. Report in tmp/time-travel-3/.
set3? = System.argv() == ["3"]
# `… 4` – set 4 (Sep 30 2026): a blast to the maybes only, a maybe who turns
# Going (and so starts hearing the countdown, street included), a guest who
# mutes the event (only a notice gets through), the start time moved.
set4? = System.argv() == ["4"]
# `… 5` – set 5 (Sep 30 2026): Fay turns from no to going (and so starts
# hearing the countdown), Cy unsubscribes from the event's email (only a
# notice gets through), a blast to everyone, the place moves to a new street
# (a kept-back street must not reach the people not coming, notice or not),
# the countdown and the wrap.
set5? = System.argv() == ["5"]

out =
  cond do
    set3? -> "tmp/time-travel-3"
    set4? -> "tmp/time-travel-4"
    set5? -> "tmp/time-travel-5"
    true -> "tmp/time-travel"
  end

# PUSH ON, as in production. With no push configured nobody "has the app"
# (`Notifications.has_app?/1`) and email stands in for every push – the first
# run reported every app user emailed for that reason. The send itself still
# fails harmlessly here (no Firebase); the trace has caught the call first.
Application.put_env(:autogenesis, :fcm, %{project_id: "time-travel", credentials: %{"type" => "service_account"}})
File.mkdir_p!(out)

# ── the catch ───────────────────────────────────────────────────────────────
{:ok, sink} = Agent.start_link(fn -> [] end)

tracer =
  spawn(fn ->
    loop = fn loop ->
      receive do
        {:trace, _pid, :call, {mod, fun, args}} ->
          Agent.update(sink, &[{mod, fun, args} | &1])
          loop.(loop)

        _ ->
          loop.(loop)
      end
    end

    loop.(loop)
  end)

# A pattern set on a module not loaded yet matches NOTHING, silently – the
# first run of this script reported no email at all for that reason. Load
# each first, and refuse to run on a pattern that caught no function.
:erlang.trace(:all, true, [:call, {:tracer, tracer}])

for {mod, fun, arity} <- [{Autogenesis.Mailer, :deliver, :_}, {Autogenesis.Push, :notify, 4}, {Autogenesis.Workers.HeldPush, :hold, :_}] do
  Code.ensure_loaded!(mod)
  n = :erlang.trace_pattern({mod, fun, arity}, true, [:global])
  if n == 0, do: raise("trace caught no #{inspect(mod)}.#{fun} – the report would be blind to it")
end

# ── the event and its people ────────────────────────────────────────────────
tag = "#{System.os_time(:microsecond)}"
confirmed = fn u -> u |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!() end
account = fn name -> {:ok, u} = Accounts.register_user(%{email: "tt-#{name}-#{tag}@example.com"}); confirmed.(u) end

owner = account.("host")
# Onboarding asks every host for a name (`has_display_name`); without one the
# guests' lines read "Mimi, for Mimi user", then a minted handle.
owner = owner |> Ecto.Changeset.change(signature_name: "Rosa") |> Repo.update!()
Autogenesis.Push.register_token(owner.id, "tok-host-#{tag}", "ios")

day = Date.utc_today() |> Date.add(30)

ast = %{
  "initial_screen" => "home",
  "state" => %{},
  "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "Supper club"}]}}
}

{:ok, build} = Sandbox.create_build(%{prompt: "supper club", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Supper Club"})
{:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(day))
{:ok, _} = Sandbox.set_event_details(build.id, %{"start_time" => "19:00", "location" => %{"name" => "Rosa's", "address" => "12 Elm Street"}, "guest_privacy" => "rsvp"})
{:ok, _} = Sandbox.set_visibility(build.id, "link", owner.id)
build = Sandbox.get_build!(build.id)

# App (going) · account without the app (going) · link guest, own address
# (maybe) · host-typed address (unanswered) · link guest, no address (going)
# · app (no).
ana = account.("ana")
Autogenesis.Push.register_token(ana.id, "tok-ana-#{tag}", "ios")
bo = account.("bo")
fay = account.("fay")
Autogenesis.Push.register_token(fay.id, "tok-fay-#{tag}", "android")

for {u, status} <- [{ana, "going"}, {bo, "going"}, {fay, "no"}] do
  :ok = Sandbox.record_participation(build, u.id)
  {:ok, _} = Rsvps.set(build.id, Integer.to_string(u.id), %{"status" => status})
end

cy_email = "tt-cy-#{tag}@gmail.com"
{:ok, cy_p} = Participants.upsert(build.id, "tt-cy-#{tag}", %{"name" => "Cy", "email" => cy_email})
{:ok, _} = Rsvps.set(build.id, "tt-cy-#{tag}", %{"status" => "maybe"})

di_email = "tt-di-#{tag}@gmail.com"
{:ok, _} = Participants.add_named(build.id, "Di", {:email, di_email})

{:ok, _} = Participants.upsert(build.id, "tt-eve-#{tag}", %{"name" => "Eve"})
{:ok, _} = Rsvps.set(build.id, "tt-eve-#{tag}", %{"status" => "going"})

with_app = [owner.id, ana.id, fay.id]

people = %{
  owner.id => "Host (app)",
  ana.id => "Ana (app, going)",
  bo.id => "Bo (account, no app, going)",
  fay.id => "Fay (app, no)"
}

emails = %{
  owner.email => "Host (app)",
  ana.email => "Ana (app, going)",
  bo.email => "Bo (account, no app, going)",
  fay.email => "Fay (app, no)",
  cy_email => "Cy (link, own address, maybe)",
  di_email => "Di (host-typed address, unanswered)"
}

# ── one phase: run it, take what left ───────────────────────────────────────
run_phase = fn name, fun ->
  Agent.update(sink, fn _ -> [] end)
  since = DateTime.utc_now()
  fun.()
  Process.sleep(2_000)

  traced = Agent.get(sink, &Enum.reverse/1)

  sends =
    Enum.flat_map(traced, fn
      {Autogenesis.Mailer, :deliver, [%Swoosh.Email{} = e | _]} ->
        for {_, addr} <- List.wrap(e.to), do: %{channel: "email", who: Map.get(emails, addr, addr), text: "#{e.subject} | #{e.text_body || ""}"}

      # A push to someone with no device reaches nobody – the call looks and
      # finds no token. Only the people with a device are counted.
      {Autogenesis.Push, :notify, [uid, title, body, _]} ->
        if uid in with_app,
          do: [%{channel: "push", who: Map.get(people, uid, "user #{uid}"), text: "#{title} | #{body}"}],
          else: []

      {Autogenesis.Workers.HeldPush, :hold, [user, title, body | _]} ->
        [%{channel: "push (held)", who: Map.get(people, user.id, "user #{user.id}"), text: "#{title} | #{body}"}]

      _ ->
        []
    end)

  inapp =
    from(d in "notification_deliveries",
      where: d.build_id == ^build.id and d.inserted_at >= ^since,
      select: {d.user_id, d.message}
    )
    |> Repo.all()
    |> Enum.map(fn {uid, msg} -> %{channel: "in-app", who: Map.get(people, uid, "user #{uid}"), text: msg} end)

  {name, sends ++ inapp}
end

# The sweeper's own query (`perform/1`) never hands it a called-off event;
# neither does this.
sweep_at = fn date ->
  fn ->
    b = Sandbox.get_build!(build.id)
    if is_nil(b.cancelled_at), do: LifecycleSweeper.sweep_dated([b], DateTime.new!(date, ~T[15:00:00], "Etc/UTC"))
  end
end
moved = Date.add(day, 2)

# A function, so the stress walk runs only when asked for.
phases3 = fn -> [
  run_phase.("A week out", sweep_at.(Date.add(day, -7))),
  run_phase.("Bo changes his answer to no", fn ->
    {:ok, _} = Rsvps.set(build.id, Integer.to_string(bo.id), %{"status" => "no"})
  end),
  run_phase.("The host calls it off", fn ->
    {:ok, off} = Sandbox.set_cancelled(build.id, true, "Rosa is ill")
    Announce.send_cancelled(off, "Rosa is ill")
  end),
  run_phase.("The day before, while it's off", sweep_at.(Date.add(day, -1))),
  run_phase.("It's back on", fn ->
    {:ok, on} = Sandbox.set_cancelled(build.id, false)
    Announce.send_restored(on)
  end),
  run_phase.("The day before, back on", sweep_at.(Date.add(day, -1))),
  run_phase.("The day of", sweep_at.(day))
] end

phases4 = fn -> [
  run_phase.("A week out", sweep_at.(Date.add(day, -7))),
  run_phase.("The host blasts the maybes", fn ->
    action = %{"type" => "notify_all", "message" => "Still deciding? We'd love you there.", "audience" => "maybe", "exclude_caller" => true}
    AutogenesisWeb.BuildChannel.Writes.run_platform_notify(action, Sandbox.get_build!(build.id), owner.id, "internal")
  end),
  run_phase.("Cy changes her answer to going", fn ->
    {:ok, _} = Rsvps.set(build.id, "tt-cy-#{tag}", %{"status" => "going"})
  end),
  run_phase.("Bo mutes the event", fn ->
    Autogenesis.EventMutes.set(build.id, Integer.to_string(bo.id), true)
  end),
  run_phase.("A guest writes in the chat", fn ->
    {:ok, m} = BuildMessages.create(build.id, ana.id, "Who's bringing dessert?")
    ChatDelivery.posted(build.id, m)
  end),
  run_phase.("The host moves the start an hour later and tells everyone", fn ->
    {:ok, _} = Sandbox.set_event_details(build.id, %{"start_time" => "20:00"})
    Announce.send_notice(Sandbox.get_build!(build.id))
  end),
  run_phase.("The day before", sweep_at.(Date.add(day, -1))),
  run_phase.("The day of", sweep_at.(day))
] end

phases5 = fn -> [
  run_phase.("A week out", sweep_at.(Date.add(day, -7))),
  run_phase.("Fay changes her answer to going", fn ->
    {:ok, _} = Rsvps.set(build.id, Integer.to_string(fay.id), %{"status" => "going"})
  end),
  run_phase.("Cy unsubscribes from the event's email", fn ->
    {:ok, _} = Participants.unsubscribe(Participants.unsubscribe_token(cy_p))
  end),
  run_phase.("The host blasts everyone", fn ->
    action = %{"type" => "notify_all", "message" => "Bring a jumper, it's on the patio.", "audience" => "everyone", "exclude_caller" => true}
    AutogenesisWeb.BuildChannel.Writes.run_platform_notify(action, Sandbox.get_build!(build.id), owner.id, "internal")
  end),
  run_phase.("The host moves it to Rosa's garden, 9 Oak Lane, and tells everyone", fn ->
    {:ok, _} = Sandbox.set_event_details(build.id, %{"location" => %{"name" => "Rosa's garden", "address" => "9 Oak Lane"}})
    Announce.send_notice(Sandbox.get_build!(build.id))
  end),
  run_phase.("The day before", sweep_at.(Date.add(day, -1))),
  run_phase.("The day of", sweep_at.(day)),
  run_phase.("The day after", sweep_at.(Date.add(day, 1)))
] end

phases = if(set3?, do: phases3.(), else: if(set4?, do: phases4.(), else: if(set5?, do: phases5.(), else: [
  run_phase.("A week out", sweep_at.(Date.add(day, -7))),
  run_phase.("A week out, swept again", sweep_at.(Date.add(day, -7))),
  run_phase.("The host moves it two days later and tells everyone", fn ->
    {:ok, _} = Sandbox.set_when(build.id, %{"date" => Date.to_iso8601(moved)})
    Announce.send_notice(Sandbox.get_build!(build.id))
  end),
  run_phase.("The day before", sweep_at.(Date.add(moved, -1))),
  run_phase.("A guest writes in the chat", fn ->
    {:ok, m} = BuildMessages.create(build.id, ana.id, "Can't wait!")
    ChatDelivery.posted(build.id, m)
  end),
  run_phase.("The host blasts everyone", fn ->
    action = %{"type" => "notify_all", "message" => "Bring a jumper, it's on the patio.", "audience" => "everyone", "exclude_caller" => true}
    AutogenesisWeb.BuildChannel.Writes.run_platform_notify(action, Sandbox.get_build!(build.id), owner.id, "internal")
  end),
  run_phase.("The day of", sweep_at.(moved)),
  run_phase.("The day after", sweep_at.(Date.add(moved, 1)))
])))

:erlang.trace(:all, false, [:call])

# ── the matrix, as checks ───────────────────────────────────────────────────
street? = fn s -> String.contains?(s.text, "Elm") or String.contains?(s.text, "Oak Lane") end
out_of_app = fn s -> s.channel in ["email", "push", "push (held)"] end

checks = fn {name, sends} ->
  notice? = String.starts_with?(name, "The host moves") or name in ["The host calls it off", "It's back on"]
  # Set 5: Fay is going from her switch on; Cy has unsubscribed from email.
  fay_going? = set5? and name not in ["A week out", "Fay changes her answer to going"]
  cy_unsubscribed? = set5? and name in ["The host blasts everyone", "The day before", "The day of", "The day after"]
  maybes_blast? = name == "The host blasts the maybes"
  # Set 4: Bo muted the event; Cy is coming from her switch on.
  bo_muted? = set4? and name in ["The day before", "The day of"]
  cy_coming? = set4? and name in ["The day before", "The day of"]
  chat? = String.starts_with?(name, "A guest writes")
  blast? = String.starts_with?(name, "The host blasts")
  countdown? = not (notice? or chat? or blast? or maybes_blast?) and not String.starts_with?(name, "Bo changes") and
    name not in ["Cy changes her answer to going", "Bo mutes the event", "Fay changes her answer to going", "Cy unsubscribes from the event's email"]
  # After Bo's "no", he is one of the people the countdown must leave alone.
  bo_no? = set3? and name in ["The day before, while it's off", "The day before, back on", "The day of"]

  [
    (for s <- sends, s.who == "Di (host-typed address, unanswered)", s.channel == "email", not notice?,
        do: "host-typed address emailed outside a notice: #{s.text}"),
    (for s <- sends, chat?, s.channel == "email", do: "the chat emailed #{s.who}"),
    (for s <- sends, s.channel == "email", String.starts_with?(s.who, "Ana") or String.starts_with?(s.who, "Fay") or String.starts_with?(s.who, "Host"),
        do: "an app user was emailed: #{s.who} – #{s.text}"),
    (for s <- sends, String.starts_with?(s.channel, "push"), String.starts_with?(s.who, "Bo"),
        do: "an account without the app was pushed: #{s.text}"),
    (for s <- sends, countdown?, out_of_app.(s), (String.starts_with?(s.who, "Fay") and not fay_going?) or (bo_no? and String.starts_with?(s.who, "Bo")),
        do: "a 'no' heard the countdown: #{s.who} – #{s.text}"),
    (for s <- sends, name == "The day before, while it's off", out_of_app.(s), do: "the countdown ran on a called-off event: #{s.who} – #{s.text}"),
    (for s <- sends, maybes_blast?, out_of_app.(s), not String.starts_with?(s.who, "Cy"),
        do: "a blast to the maybes reached #{s.who}: #{s.text}"),
    (for s <- sends, bo_muted?, out_of_app.(s), String.starts_with?(s.who, "Bo"), do: "a muted guest heard the countdown: #{s.text}"),
    (for s <- sends, cy_unsubscribed?, s.channel == "email", String.starts_with?(s.who, "Cy"), do: "an unsubscribed address was emailed outside a notice: #{s.text}"),
    # A notice never goes to the host who made the change (DELIVERY-MATRIX).
    (for s <- sends, notice?, out_of_app.(s), String.starts_with?(s.who, "Host"), do: "the host was sent their own notice: #{s.text}"),
    # The host's own lines (the desk's "blast everyone the details?") are
    # theirs; a GUEST line – Mimi speaking for them – is not.
    (for s <- sends, out_of_app.(s), String.starts_with?(s.who, "Host"), String.contains?(s.text, "Mimi, for"),
        do: "the host was sent a line meant for guests: #{s.text}"),
    (for s <- sends, street?.(s), (String.starts_with?(s.who, "Cy") and not cy_coming?) or String.starts_with?(s.who, "Di"),
        do: "the street reached someone not coming: #{s.who}")
  ]
  |> List.flatten()
  |> then(fn breaches ->
    if name == "A week out, swept again" and Enum.any?(sends, out_of_app),
      do: ["the week-out countdown went out twice" | breaches],
      else: breaches
  end)
end

expect_reached = fn phases ->
  by = Map.new(phases)

  if(set5?, do: [
    {"The host blasts everyone", "Fay (app, no)", "push", "a blast to everyone pushes a guest who turned going"},
    {"The host moves it to Rosa's garden, 9 Oak Lane, and tells everyone", "Cy (link, own address, maybe)", "email", "a notice reaches an address that unsubscribed"},
    {"The host moves it to Rosa's garden, 9 Oak Lane, and tells everyone", "Di (host-typed address, unanswered)", "email", "a notice reaches every address"},
    {"The host moves it to Rosa's garden, 9 Oak Lane, and tells everyone", "Fay (app, no)", "push", "a notice pushes an app user"},
    {"The day before", "Fay (app, no)", "push", "the countdown reaches a 'no' who turned going"},
    {"The day before", "Bo (account, no app, going)", "email", "the countdown emails an account without the app"}
  ], else: if(set4?, do: [
    {"The host blasts the maybes", "Cy (link, own address, maybe)", "email", "a blast to the maybes reaches a maybe who gave her own address"},
    {"The host moves the start an hour later and tells everyone", "Bo (account, no app, going)", "email", "a notice reaches a guest who muted the event"},
    {"The host moves the start an hour later and tells everyone", "Di (host-typed address, unanswered)", "email", "a notice reaches every address"},
    {"The day before", "Cy (link, own address, maybe)", "email", "the countdown reaches a maybe who turned going"},
    {"The day before", "Ana (app, going)", "push", "the countdown pushes an app user"}
  ], else: if(set3?, do: [
    {"The host calls it off", "Di (host-typed address, unanswered)", "email", "a call-off reaches every address"},
    {"The host calls it off", "Fay (app, no)", "push", "a call-off reaches a 'no'"},
    {"The host calls it off", "Bo (account, no app, going)", "email", "a call-off reaches a guest who just said no"},
    {"The host calls it off", "Ana (app, going)", "push", "a call-off pushes an app user"},
    {"It's back on", "Di (host-typed address, unanswered)", "email", "a back-on reaches every address"},
    {"It's back on", "Ana (app, going)", "push", "a back-on pushes an app user"},
    {"The day before, back on", "Ana (app, going)", "push", "the countdown resumes once it's back on"}
  ], else: [
    {"The host moves it two days later and tells everyone", "Di (host-typed address, unanswered)", "email", "a notice reaches every address"},
    {"The host moves it two days later and tells everyone", "Fay (app, no)", "push", "a notice reaches a 'no'"},
    {"A week out", "Bo (account, no app, going)", "email", "the countdown emails an account without the app"},
    {"A week out", "Ana (app, going)", "push", "the countdown pushes an app user"}
  ])))
  |> Enum.reject(fn {phase, who, ch, _} ->
    Enum.any?(Map.get(by, phase, []), &(&1.who == who and String.starts_with?(&1.channel, ch)))
  end)
  |> Enum.map(fn {phase, _, _, why} -> "#{phase}: missing – #{why}" end)
end

breaches = Enum.flat_map(phases, fn {n, _} = p -> Enum.map(checks.(p), &"#{n}: #{&1}") end) ++ expect_reached.(phases)

report =
  [
    "# Time travel – who heard what (#{Date.utc_today()})\n",
    if(set3? or set4? or set5?,
      do:
        if(set5?, do: "Event: Supper Club, #{day}; Fay turns going, Cy unsubscribes, a blast, the place moves to 9 Oak Lane, the wrap.\n", else: if(set4?,
          do: "Event: Supper Club, #{day}; a blast to the maybes, Cy turns going, Bo mutes it, the start moves.\n",
          else: "Event: Supper Club, #{day}; Bo turns to no, it is called off, then back on.\n"
        )),
      else: "Event: Supper Club, #{day} → moved to #{moved}; address kept for people who answered.\n"),
    for {name, sends} <- phases do
      rows =
        if sends == [],
          do: "_nothing left the platform_\n",
          else:
            "| who | channel | what |\n|---|---|---|\n" <>
              Enum.map_join(sends, "\n", fn s -> "| #{s.who} | #{s.channel} | #{s.text |> String.replace("\n", " ") |> String.replace("|", "/") |> String.slice(0, 140)} |" end) <> "\n"

      "\n## #{name}\n\n" <> rows
    end,
    "\n## Breaches of DELIVERY-MATRIX.md\n\n",
    if(breaches == [], do: "None.\n", else: Enum.map_join(breaches, "\n", &"- #{&1}") <> "\n")
  ]
  |> IO.iodata_to_binary()

File.write!(Path.join(out, "report.md"), report)
IO.puts(report)
if breaches != [], do: System.halt(1)
