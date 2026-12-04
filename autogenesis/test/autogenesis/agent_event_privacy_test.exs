defmodule Autogenesis.AgentEventPrivacyTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, Addresses, AgentEvents, InsertTemplates, Repo, Sandbox}
  alias Autogenesis.AgentEvents.Privacy

  test "delegated projection removes secret and contact fields across roles while preserving venue dates and ordinary labels" do
    rows = [
      %{
        "caption" => "Book club",
        "when" => "2027-03-22T14:00:00Z",
        "address" => "19 Queen Street",
        "guestEmail" => "private label",
        "extra" => %{"k" => "Call +44 (0)20 7946 0958"},
        "door_code" => "attic",
        "caption2" => "Contact Sam at person@example.org."
      }
    ]

    assert [
             %{
               "caption" => "Book club",
               "when" => "2027-03-22T14:00:00Z",
               "address" => "19 Queen Street",
               "extra" => %{"k" => nil},
               "caption2" => nil
             } = safe
           ] = Privacy.redact(rows)

    refute Map.has_key?(safe, "guestEmail")
    refute Map.has_key?(safe, "door_code")
    refute Privacy.safe_text("guest-room", "user.contact")
    refute Privacy.safe_text("Guest cell 555-0198")
    assert Privacy.safe_text("2027-03-22 11:30") == "2027-03-22 11:30"
  end

  test "host and guest discovery cannot publish contacts disguised as claim labels; the normal claim remains usable" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    owner = actor()
    guest = actor()
    {:ok, board, _seeds, extra} = InsertTemplates.materialize_fragment("signup_slots", %{})

    rows =
      for {id, label} <- [
            {"a", "Carry cushions"},
            {"b", "Call +1 (212) 555-0198"},
            {"c", "Sam person@example.org"}
          ],
          do: %{
            "id" => id,
            "label" => label,
            "email" => "secret mailbox",
            "available" => true,
            "who" => "",
            "name" => ""
          }

    ast = %{
      "initial_screen" => "home",
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            Map.put(board, "mode", "book"),
            Map.merge(board, %{"mode" => "book", "label_key" => "email"})
          ]
        }
      },
      "state" => %{"slots" => rows},
      "actions" => extra["actions"]
    }

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "Party",
        title: "Party",
        raw_code: Jason.encode!(ast),
        owner_id: owner.user_id
      })

    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.user_id)
    refs = %{"event_url" => Addresses.url_for(build)}

    for actor <- [owner, guest] do
      assert {:ok, data} = AgentEvents.call("list_interactions", refs, actor)

      assert [%{"interaction_id" => id, "label" => "Claim Carry cushions"}] =
               Enum.filter(data["interactions"], &(&1["kind"] == "claim"))

      assert is_binary(id)
      encoded = Jason.encode!(data)
      for secret <- ["212", "0198", "person@", "secret mailbox"], do: refute(encoded =~ secret)
    end
  end

  defp actor do
    {:ok, user} = Accounts.register_user(%{email: "private-#{Ecto.UUID.generate()}@example.org"})
    %{user_id: user.id, grant_id: user.id, scopes: ~w(events:read events:participate)}
  end
end
