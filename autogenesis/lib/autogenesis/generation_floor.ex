defmodule Autogenesis.GenerationFloor.Capture do
  use Ecto.Schema

  schema "page_quality_captures" do
    field :build_id, :integer
    field :revision, :string
    field :capture, :string
    field :grade, :string
    timestamps(type: :utc_datetime)
  end
end

defmodule Autogenesis.GenerationFloor do
  @moduledoc """
  GAP-PLAN C2 — the FLOOR metric. The validator/repair/exemplar machine
  optimizes correctness; first-paint QUALITY was unmeasured, and a guest who
  lands on one embarrassing page blames the platform. This borrows the
  decline-calibration pattern (stash + sample + grade):

    1. SAMPLE — every Nth fresh build (`:floor_sample_every`, default 5) is
       flagged on its build payload (`floor_sample`); the owner's client
       snapshots the page's first paint and uploads it through the ordinary
       validated presign flow, then reports the URL here.
    2. STASH — the URL lands on that build's `generation_costs` row
       (`floor_capture_key`), next to its cost, rung, exemplars and clone
       slug — so a grade joins to everything that produced the pixels.
    3. GRADE — a weekly human pass grades ~20 on a 3-point scale
       (`proud | fine | embarrassing`; `mix run scripts/floor_review.exs`
       lists the ungraded ones, `grade/2` records a verdict). "Embarrassing
       rate" is the number the exemplar and vibe work is managed against.
  """

  import Ecto.Query
  alias Autogenesis.{AgentDrafts, GenerationCost, Repo, Uploads}
  alias Autogenesis.GenerationFloor.Capture
  alias Autogenesis.Sandbox.Build

  @grades ~w(proud fine embarrassing)

  def grades, do: @grades

  @doc "Is this build one the client should capture?"
  def sample?(%{id: id}) when is_integer(id) do
    every = Application.get_env(:autogenesis, :floor_sample_every, 5)
    is_integer(every) and every > 0 and rem(id, every) == 0
  end

  def sample?(_), do: false

  @doc """
  Attach a first-paint capture URL to the build's most recent BUILD cost row.
  Owner-gated by the caller. :noop when the build has no build row.
  """
  def record_capture(build_id, url) when is_integer(build_id) and is_binary(url) do
    case latest_build_row(build_id) do
      nil ->
        :noop

      %GenerationCost{} = row ->
        row
        |> Ecto.Changeset.change(floor_capture_key: String.slice(url, 0, 500))
        |> Repo.update()
        |> case do
          {:ok, _} -> :ok
          other -> other
        end
    end
  end

  @doc "Record the human grade for a cost row."
  def grade(cost_id, grade) when grade in @grades do
    case Repo.get(GenerationCost, cost_id) do
      nil -> {:error, :not_found}
      row -> row |> Ecto.Changeset.change(floor_grade: grade) |> Repo.update()
    end
  end

  def grade(_, _), do: {:error, :bad_grade}

  @doc "Ungraded captures, newest first – the review queue."
  def review_queue(limit \\ 20) do
    from(c in GenerationCost,
      where: not is_nil(c.floor_capture_key) and is_nil(c.floor_grade),
      order_by: [desc: c.inserted_at],
      limit: ^limit,
      select: %{
        id: c.id,
        build_id: c.build_id,
        capture: c.floor_capture_key,
        rung: c.rung,
        clone_slug: c.clone_slug,
        exemplars: c.exemplars,
        vibe: c.vibe,
        prompt: c.prompt,
        inserted_at: c.inserted_at
      }
    )
    |> Repo.all()
  end

  @doc "Grade counts over the last `days` – the embarrassing rate's inputs."
  def rates(days \\ 30) do
    since = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

    from(c in GenerationCost,
      where: not is_nil(c.floor_grade) and c.inserted_at >= ^since,
      group_by: c.floor_grade,
      select: {c.floor_grade, count(c.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp latest_build_row(build_id) do
    from(c in GenerationCost,
      where: c.build_id == ^build_id and c.kind == "build",
      order_by: [desc: c.inserted_at],
      limit: 1
    )
    |> Repo.one()
  end

  # Agent-authored pages can have a sampled revision without any model-cost row.
  defp sampled?(id) do
    every = Application.get_env(:autogenesis, :page_quality_sample_every, 0)
    is_integer(every) and every > 0 and rem(id, every) == 0
  end

  def next_revision(%Build{id: id, raw_code: code} = build) when is_binary(code) do
    if sampled?(id) do
      revision = AgentDrafts.design_fingerprint(build)

      if !Repo.exists?(from c in Capture, where: c.build_id == ^id and c.revision == ^revision),
        do: revision
    end
  catch
    {:draft_error, :invalid_document, _} -> nil
  end

  def next_revision(_), do: nil

  def record_capture(build_id, owner_id, revision, url)
      when is_binary(url) and byte_size(url) <= 2048 and is_binary(revision) do
    Repo.transaction(fn ->
      build =
        Repo.one(
          from b in Build, where: b.id == ^build_id and b.owner_id == ^owner_id, lock: "FOR SHARE"
        )

      unless build && sampled?(build_id), do: Repo.rollback(:forbidden)
      unless AgentDrafts.design_fingerprint(build) == revision, do: Repo.rollback(:stale_revision)
      key = Uploads.key_for_url(url)
      unless key && Uploads.upload_owner(key) == owner_id && String.ends_with?(key, ".png"),
        do: Repo.rollback(:invalid)
      capture = %Capture{build_id: build_id, revision: revision, capture: Uploads.file_url(key)}
      Repo.insert!(capture, on_conflict: :nothing, conflict_target: [:build_id, :revision])
      :ok
    end)
  end

  def record_capture(_, _, _, _), do: {:error, :invalid}

  def grade_revision(id, grade) when grade in @grades do
    case Repo.get(Capture, id) do
      nil -> {:error, :not_found}
      capture -> capture |> Ecto.Changeset.change(grade: grade) |> Repo.update()
    end
  end

  def grade_revision(_, _), do: {:error, :bad_grade}

  def revision_review_queue(limit \\ 20) do
    Repo.all(
      from c in Capture,
        where: is_nil(c.grade),
        order_by: [desc: c.inserted_at, desc: c.id],
        limit: ^limit
    )
  end

  def revision_rates(days \\ 30) do
    since = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

    from(c in Capture,
      where: not is_nil(c.grade) and c.inserted_at >= ^since,
      group_by: c.grade,
      select: {c.grade, count(c.id)}
    )
    |> Repo.all()
    |> Map.new()
  end
end
