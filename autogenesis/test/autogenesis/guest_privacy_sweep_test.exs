defmodule Autogenesis.GuestPrivacySweepTest do
  @moduledoc """
  SEND-PLAN §12 – THE HOST IS NEVER TOLD WHAT A GUEST DID WITH A MESSAGE.

  The first pass of §12 removed the watchers and rewrote the refusals, and
  shipped with NO TEST. That is how this regression survived it: the `stopped`
  filter came off `past_guests/2` while the `email_opt_out` filter one function
  below it stayed, and nothing anywhere said the two were the same leak.

  So every test here pins the RULE rather than a sentence, in the one shape a
  wrong fix cannot pass:

    * a list the host reads must not MOVE when a guest makes a choice, because
      a count that moves by one is a name; and
    * two guests who are unreachable for different reasons – one who chose it,
      one who never had an address – must be described to the host in the same
      words, because a difference in the words is the disclosure.

  Asserting a literal string would pass again the moment somebody writes a new
  sentence that names the guest's choice. Invariance and indistinguishability
  will not.
  """
  use ExUnit.Case

  alias Autogenesis.{EventBrief, HostAudience, Participants, Repo, Rsvps, Sandbox}

  @ast Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "priv-#{tag}-#{uniq()}@example.com"})
    u
  end

  defp event do
    owner = account("owner")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "privacy", raw_code: @ast, owner_id: owner.id, title: "Supper club", icon: "🍲"})

    {build, owner}
  end

  defp guest(build, name, attrs \\ %{}) do
    token = "guest:priv-#{uniq()}"
    {:ok, p} = Participants.upsert(build.id, token, Map.merge(%{"name" => name}, attrs))
    {token, p}
  end

  defp opt_out(p) do
    {:ok, p} = p |> Sandbox.Participant.changeset(%{"email_opt_out" => true}) |> Repo.update()
    p
  end

  # Every address the host's past-guest picker would offer them, flattened
  # across events and sorted – the list whose LENGTH is the leak.
  defp listed(host_id) do
    host_id
    |> HostAudience.past_guests()
    |> Enum.flat_map(&Enum.map(&1["people"], fn p -> p["email"] end))
    |> Enum.sort()
  end

  # (The private-line words and refusal codes that stood here went with a
  # host writing first, retired by MESSAGES-PLAN on Sep 25 2026: only a guest
  # starts a private line now, so there is no "can I reach them" question for
  # a host to be told the answer to.)

  # ── the filters: a host-facing list must not move ──────────────────────────

  describe "the desk's 'hasn't answered' list does not move when somebody unsubscribes" do
    test "an unsubscribed invitation is still outstanding, and still named" do
      {build, _owner} = event()
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
      {:ok, p} = Participants.invite_by_email(build.id, "cust-#{uniq()}@example.com", "Cust")

      before = EventBrief.build(build.id).outstanding
      assert p.token in Enum.map(before, & &1.key), "the fixture never reached the list"

      opt_out(p)

      assert EventBrief.build(build.id).outstanding == before,
             "the host's outstanding list shrank when a guest unsubscribed – the count that moves is the name"
    end

    test "and the send still honours it: the chase does not mail them (the pair)" do
      {build, _owner} = event()
      {:ok, p} = Participants.invite_by_email(build.id, "cust-#{uniq()}@example.com", "Cust")

      assert p.token in Rsvps.chase_keys(build.id)
      opt_out(p)

      # The list is the truth, the send is the guest's choice, and neither one
      # reports the other.
      refute p.token in Rsvps.chase_keys(build.id),
             "the opt-out belongs at the send – removing it there would mail somebody who said no"
    end
  end

  describe "the host's past-guest list does not move when somebody opts out of anything" do
    setup do
      {build, owner} = event()
      email = "past-#{uniq()}@example.com"
      {token, p} = guest(build, "Kit", %{"email" => email})
      {:ok, _} = Rsvps.set(build.id, token, %{"status" => "going"})

      %{owner: owner, email: email, participant: p}
    end

    test "unsubscribing from that event's emails does not remove them", ctx do
      before = listed(ctx.owner.id)
      assert ctx.email in before, "the fixture never reached the list"

      opt_out(ctx.participant)

      assert listed(ctx.owner.id) == before,
             "150 invited and 148 listed tells the host what the other two chose"
    end

    test "nor does asking to stop hearing from this host", ctx do
      before = listed(ctx.owner.id)
      assert ctx.email in before

      {:ok, _} = HostAudience.stop(ctx.owner.id, ctx.email)

      # This half was fixed in the first §12 pass and never pinned. It is
      # pinned here, beside the one that was missed because of it.
      assert listed(ctx.owner.id) == before,
             "a stopped address disappearing from the host's own list is the same leak by subtraction"
    end
  end
end
