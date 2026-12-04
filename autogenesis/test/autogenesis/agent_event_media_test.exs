defmodule Autogenesis.AgentEventMediaTest do
  use ExUnit.Case, async: false
  alias Autogenesis.{Accounts, AgentEvents, Memories, Repo, S3Stub, Sandbox, Screening, Uploads}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    S3Stub.install()
    on_exit(&S3Stub.uninstall/0)

    owner = actor()
    guest = actor()
    doc = Jason.encode!(%{"ui" => %{"type" => "Page", "children" => []}, "state" => %{}})

    {:ok, build} =
      Sandbox.create_build(%{
        owner_id: owner.user_id,
        title: "Dinner",
        prompt: "Dinner",
        raw_code: doc
      })

    {:ok, _} =
      Sandbox.set_event_details(build.id, %{"archetype" => "gathering", "photo_approval" => true})

    {:ok, _} =
      Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), -1)))

    {:ok, event} = Sandbox.set_visibility(build.id, "link", owner.user_id)
    :ok = Sandbox.add_member(event, guest.user_id, "invite")
    %{event: event, guest: guest, owner: owner, ref: %{"event_id" => event.id}}
  end

  defp actor do
    {:ok, u} = Accounts.register_user(%{email: "photo-#{Ecto.UUID.generate()}@example.org"})
    %{user_id: u.id, grant_id: u.id, scopes: ["events:participate"]}
  end

  test "a guest agent contributes through the native drop, once, subject to host approval", c do
    Application.put_env(:autogenesis, :screening_sync, true)

    Application.put_env(:autogenesis, :screening_judge, fn _, _, _ ->
      {:ok, %{"okay" => true, "alt" => "Friends gathered around a dinner table"}}
    end)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :screening_sync)
      Application.delete_env(:autogenesis, :screening_judge)
    end)

    params =
      Map.merge(c.ref, %{"filename" => "table.jpg", "content_type" => "image/jpeg", "size" => 4})

    assert {:ok, %{"protocol" => "put", "file_url" => url}} =
             AgentEvents.call("prepare_event_upload", params, c.guest)

    S3Stub.put(Uploads.key_for_url(url), <<255, 216, 255, 224>>)

    args =
      Map.merge(c.ref, %{"url" => url, "kind" => "image", "idempotency_key" => "dinner-table"})

    assert {:ok, %{"outcome" => "submitted"} = receipt} =
             AgentEvents.call("submit_event_upload", args, c.guest)

    assert {:ok, ^receipt} = AgentEvents.call("submit_event_upload", args, c.guest)
    assert [item] = Memories.items(c.event)
    assert item["url"] == url
    assert Screening.alts(c.event.id)[Uploads.key_for_url(url)] ==
             "Friends gathered around a dinner table"
    assert Memories.items_for(c.event, actor().user_id) == []
  end

  test "submission rejects another participant’s upload and grants without participation", c do
    args =
      Map.merge(c.ref, %{
        "url" => Uploads.file_url("prompt-uploads/#{c.owner.user_id}/table.jpg"),
        "kind" => "image",
        "idempotency_key" => "one"
      })

    assert {:error, "upload_refused", _} = AgentEvents.call("submit_event_upload", args, c.guest)

    assert {:error, "insufficient_scope", _} =
             AgentEvents.call("submit_event_upload", args, %{c.guest | scopes: ["events:read"]})

    assert Memories.items(c.event) == []
  end
end
