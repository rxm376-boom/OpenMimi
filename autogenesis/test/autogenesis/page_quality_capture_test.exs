defmodule Autogenesis.PageQualityCaptureTest do
  use ExUnit.Case
  import Ecto.Query
  alias Autogenesis.{Accounts, AgentDrafts, GenerationFloor, Repo, Sandbox}
  alias Autogenesis.GenerationFloor.Capture

  test "a captured design can be graded once sampled without a model generation" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    prior = Application.fetch_env!(:autogenesis, :page_quality_sample_every)
    on_exit(fn -> Application.put_env(:autogenesis, :page_quality_sample_every, prior) end)
    Application.put_env(:autogenesis, :page_quality_sample_every, 1)

    {:ok, owner} =
      Accounts.register_user(%{email: "floor-#{System.unique_integer([:positive])}@example.org"})

    {:ok, build} =
      Sandbox.create_build(%{
        owner_id: owner.id,
        prompt: "Supper",
        title: "Supper",
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page"}},"actions":{},"state":{}})
      })

    revision = GenerationFloor.next_revision(build)
    assert revision == AgentDrafts.design_fingerprint(build)
    detail = AutogenesisWeb.ChannelSerializers.build_detail(build)
    assert Autogenesis.GuestPrivacy.gate_detail(detail, build, owner.id)["floor_revision"] == revision
    refute Map.has_key?(Autogenesis.GuestPrivacy.gate_detail(detail, build, nil), "floor_revision")
    url = Autogenesis.Uploads.file_url("prompt-uploads/#{owner.id}/supper.png")

    assert {:error, :forbidden} =
             GenerationFloor.record_capture(build.id, owner.id + 1, revision, url)

    assert {:error, :stale_revision} =
             GenerationFloor.record_capture(build.id, owner.id, "stale", url)

    assert {:error, :invalid} = GenerationFloor.record_capture(build.id, owner.id, revision, "https://other.example/supper.png")
    assert {:ok, :ok} = GenerationFloor.record_capture(build.id, owner.id, revision, url)

    assert {:ok, :ok} =
             GenerationFloor.record_capture(build.id, owner.id, revision, url <> "?retry")

    assert is_nil(GenerationFloor.next_revision(build))
    capture = Repo.one!(from c in Capture, where: c.build_id == ^build.id)
    assert capture.capture == url
    assert Enum.any?(GenerationFloor.revision_review_queue(), &(&1.id == capture.id))
    assert {:ok, %{grade: "fine"}} = GenerationFloor.grade_revision(capture.id, "fine")
    assert GenerationFloor.revision_rates()["fine"] > 0
    changed = Repo.update!(Ecto.Changeset.change(build, title: "Sunday supper"))
    assert GenerationFloor.next_revision(changed) != revision
  end
end
