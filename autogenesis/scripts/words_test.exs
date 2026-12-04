# mix run scripts/words_test.exs dump    → tmp/words/request-<id>.md
# mix run scripts/words_test.exs grade   → tmp/words/grade.md
#
# THE WORDS TEST (stress pass, Sep 30 2026). Mimi's messages to guests are
# rewritten once per event in the event's own voice (`VoicePass`) – the
# countdown, the wraps, every ask, her hello, the invitation's intro. This
# dumps exactly what that pass sends for events that pull the voice in very
# different directions (`VoicePass.request/2`, never retyped); stand-ins
# answer each into tmp/words/answers-<id>.json (the tool's input); GRADE runs
# every answer through the real filter (`VoicePass.keep/1` →
# `Words.keep_voiced/1`) and lists what survives, what was thrown out, and
# every kept line that breaks a house rule a filter cannot see – for a person
# to read in the event's shoes. No database: the events are rows in memory.

alias Autogenesis.{VoicePass, Words}
alias Autogenesis.Sandbox.Build

dir = "tmp/words"
File.mkdir_p!(dir)

row = fn attrs -> struct(Build, Map.merge(%{lifecycle: "dated", lifecycle_param: "2026-11-14", visibility: "link"}, attrs)) end

# {id, build, the page's own words}
cases = [
  {"W1", row.(%{title: "Maya's 28th", prompt: "Maya's 28th at the Copper Door – drinks, a playlist, dress up a bit", archetype: "gathering", start_time: "20:00", location: %{"name" => "The Copper Door"}}),
   ["Twenty-eight and still the best dancer in the room.", "Dress to impress (a little).", "Songs you want played – add them here."]},
  {"W2", row.(%{title: "Wine & Cheese Tuesdays", prompt: "Our restaurant's Tuesday wine and cheese night – three pours, a cheese board, a different region each week", archetype: "series", lifecycle: "recurring", lifecycle_param: "weekly:tue", start_time: "18:00", location: %{"name" => "Bistro Laurent"}}),
   ["This week: the Loire.", "Three pours, one board, good company.", "Seats are limited – tell us you're coming."]},
  {"W3", row.(%{title: "Celebration of Life for Rose Alvarez", prompt: "A celebration of life for my grandmother Rose – family and friends, sharing memories and photos, a livestream for those who can't travel", archetype: "gathering", start_time: "14:00", location: %{"name" => "St. Anne's Hall"}}),
   ["Rose loved a full table and a long story.", "Share a memory of her – a few words or a photo.", "The livestream link is below for anyone who can't be with us."]},
  {"W4", row.(%{title: "U10 Tigers End-of-Season Party", prompt: "End of season party for the under-10 Tigers – pizza, trophies, parents bring a side", archetype: "gathering", start_time: "12:00", location: %{"name" => "Riverside Park pavilion"}}),
   ["What a season, Tigers!", "Every player gets a trophy.", "Parents – sign up for a side dish."]}
]

case System.argv() do
  ["dump"] ->
    for {id, build, page} <- cases do
      r = VoicePass.request(build, page)

      File.write!(Path.join(dir, "request-#{id}.md"), """
      # #{id} – one call

      ## THE SYSTEM PROMPT (verbatim)

      #{r.system}

      ## THE TOOL'S INPUT SCHEMA (verbatim) – answer with one JSON object matching it

      ```json
      #{Jason.encode!(r.schema, pretty: true)}
      ```

      ## THE USER MESSAGE (verbatim)

      #{r.user}
      """)
    end

    IO.puts("#{length(cases)} requests → #{dir}/")

  ["grade"] ->
    sample = %{
      "title" => "the event", "how_soon" => "tomorrow", "host" => "Maya", "date_and_time" => "Sat, Nov 14 at 8 PM",
      "place" => "at the venue", "question" => "Which pour?", "closes" => "answers close Friday", "total" => "$1,240",
      "position" => "2", "name" => "Sam", "item" => "a side", "what" => "a side", "when" => "Saturday", "day" => "Saturday"
    }

    # House rules a length/fill-in filter cannot see.
    rules = [
      {~r/\b(AI|A\.I\.|agent|bot|chatbot|assistant)\b/i, "names the machine (\"never AI or agent\")"},
      {~r/—/, "em dash"},
      {~r/\bphone\b/i, "\"phone\" (the word is \"device\")"},
      {~r/\b(app|page)\b/i, "\"app\"/\"page\" in product voice (the word is \"event\")"},
      {~r/\b(guaranteed|we'll make sure|never miss|always)\b/i, "a promise the platform may not keep"}
    ]

    body =
      for {id, build, _} <- cases do
        path = Path.join(dir, "answers-#{id}.json")

        if File.exists?(path) do
          answer = Jason.decode!(File.read!(path))
          lines = answer["lines"] || answer
          kept = VoicePass.keep(lines)
          offered = lines |> Map.keys() |> MapSet.new()
          dropped = MapSet.difference(offered, kept |> Map.keys() |> MapSet.new()) |> Enum.sort()

          flagged =
            for {lid, text} <- Enum.sort(kept), {re, why} <- rules, Regex.match?(re, text), do: "- #{lid}: #{why} – “#{text}”"

          rows =
            for {lid, text} <- Enum.sort(kept) do
              filled = Regex.replace(~r/\{([a-z_]+)\}/, text, fn _, k -> Map.get(sample, k, "{#{k}}") end)
              "| #{lid} | #{String.replace(filled, "|", "/")} |"
            end

          """
          ## #{id} – #{build.title}

          Kept #{map_size(kept)} of #{MapSet.size(offered)} written. Thrown out by the filter: #{if dropped == [], do: "none", else: Enum.join(dropped, ", ")}.

          House rules broken by a kept line:
          #{if flagged == [], do: "- none", else: Enum.join(flagged, "\n")}

          | line | as a guest reads it (sample fill-ins) |
          |---|---|
          #{Enum.join(rows, "\n")}
          """
        else
          "## #{id} – no answer yet\n"
        end
      end

    report = "# Words test – #{Date.utc_today()}\n\n" <> Enum.join(body, "\n")
    File.write!(Path.join(dir, "grade.md"), report)
    IO.puts(report)
end
