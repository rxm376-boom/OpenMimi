# GAP-PLAN C2 — the weekly floor pass.
#
#   MIX_ENV=dev mix run scripts/floor_review.exs            # list the review queue
#   MIX_ENV=dev mix run scripts/floor_review.exs 123 fine   # grade cost row 123
#   MIX_ENV=dev mix run scripts/floor_review.exs rates      # last 30 days' grades
#
# Grades: proud | fine | embarrassing. Open each capture URL, look at it the
# way a guest would for two seconds, grade it. Twenty a week is enough.

# Prefix any command with "revision" to inspect the separate queue of
# revision-bound publications. The two queues use independent record IDs.
alias Autogenesis.GenerationFloor

{queue_type, args} =
  case System.argv() do
    ["revision" | rest] -> {:revision, rest}
    rest -> {:generation, rest}
  end

case args do
  ["rates"] ->
    rates =
      if queue_type == :revision,
        do: GenerationFloor.revision_rates(30),
        else: GenerationFloor.rates(30)

    total = rates |> Map.values() |> Enum.sum()

    Enum.each(GenerationFloor.grades(), fn g ->
      n = Map.get(rates, g, 0)
      pct = if total > 0, do: Float.round(n / total * 100, 1), else: 0.0
      IO.puts("#{String.pad_trailing(g, 13)} #{n}  (#{pct}%)")
    end)

    IO.puts("total graded (30d): #{total}")

  [id, grade] ->
    id = String.to_integer(id)

    result =
      if queue_type == :revision,
        do: GenerationFloor.grade_revision(id, grade),
        else: GenerationFloor.grade(id, grade)

    case result do
      {:ok, _} -> IO.puts("graded #{id} as #{grade}")
      other -> IO.puts("failed: #{inspect(other)}")
    end

  _ ->
    queue =
      if queue_type == :revision,
        do: GenerationFloor.revision_review_queue(20),
        else: GenerationFloor.review_queue(20)

    if queue == [] do
      IO.puts("nothing to grade — no ungraded captures")
    else
      Enum.each(queue, fn r ->
        if queue_type == :revision do
          IO.puts("##{r.id}  build #{r.build_id}  revision #{r.revision}  #{r.capture}")
        else
          IO.puts("""
          ##{r.id}  build #{r.build_id}  #{r.inserted_at}
            rung=#{r.rung || "-"} clone=#{r.clone_slug || "-"} vibe=#{r.vibe || "-"} exemplars=#{Enum.join(r.exemplars || [], ",")}
            prompt: #{String.slice(r.prompt || "", 0, 100)}
            #{r.capture}
          """)
        end
      end)

      prefix = if queue_type == :revision, do: "revision ", else: ""

      IO.puts(
        "grade with: mix run scripts/floor_review.exs #{prefix}<id> proud|fine|embarrassing"
      )
    end
end
