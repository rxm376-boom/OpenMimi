defmodule AutogenesisWeb.BuildChannel.People do
  @moduledoc """
  UX-AUDIT-4 M2 and M4 in People: the bounced addresses a host fixes, the
  people a host puts on the list by name, and what a guest is told when the
  address they gave bounced.

  The channel keeps its `handle_in/3` clauses; these are what they call. Any
  host may do all of it – co-hosts run the event (owner, Sep 16 2026) – and
  the write paths are `Autogenesis.AddByName` and `Autogenesis.BounceFix`,
  which Ask Mimi's card reaches through the very same channel event.
  """

  alias Autogenesis.{AddByName, BounceFix, HostCard, Participants, Sandbox}
  alias Autogenesis.Sandbox.Participant
  alias AutogenesisWeb.BuildChannel.Writes

  # The invitation door's own budget (`handle_in("invite")`): an added
  # contact and a corrected address each send an invitation, so they spend
  # from the same allowance rather than opening a second one.
  @invite_limits [{20, 60}, {100, 3600}]

  # ── M4: "Add someone by name" ───────────────────────────────────────────

  @doc """
  `add_by_name` – People's form, or the tap on Ask Mimi's card (`"door" =>
  "ask_mimi"`). Params: `name`, `party`, `answer`, `contact`.
  """
  def add_by_name(socket, params) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    door = if params["door"] == "ask_mimi", do: "ask_mimi", else: "people"

    reply =
      cond do
        not Writes.host?(user_id, build) ->
          {:error, %{code: "forbidden", message: "Only a host can add people to the list."}}

        true ->
          with {:ok, checked} <- AddByName.check(build, params),
               :ok <- invite_budget(build, user_id, checked.contact),
               {:ok, p, sent} <- AddByName.add(AutogenesisWeb.BuildChannel.rsvp_ctx(socket), build, user_id, checked, door) do
            {:ok,
             %{
               "id" => p.id,
               "key" => p.token,
               "name" => p.name,
               "party" => checked.party,
               "answer" => checked.answer,
               "sent" => sent["kind"],
               "text" => sent["text"]
             }}
          else
            {:error, code, words} -> {:error, %{code: code, message: words}}
          end
      end

    HostCard.track_reply({:reply, reply, socket}, build, user_id, "add_guest", ["name"], params)
  end

  @doc "`add_guest_contact` – an email or a number for somebody added by name."
  def add_contact(socket, %{"id" => id, "contact" => raw}) do
    with_host(socket, fn build, user_id ->
      case Participants.get_by_id(build.id, id) do
        %Participant{} = p ->
          contact = Participants.contact(to_string(raw || ""))

          with :ok <- invite_budget(build, user_id, contact),
               {:ok, updated, sent} <- AddByName.add_contact(build, user_id, p, raw) do
            {:ok, %{"id" => updated.id, "email" => updated.email, "phone" => updated.phone, "sent" => sent["kind"], "text" => sent["text"]}}
          else
            {:error, code, words} -> {:error, %{code: code, message: words}}
          end

        _ ->
          {:error, %{code: "not_found", message: "They're no longer on the list."}}
      end
    end)
  end

  def add_contact(socket, _params),
    do: {:reply, {:error, %{code: "invalid", message: "Missing who or the contact"}}, socket}

  # ── M2: a bounced address ───────────────────────────────────────────────

  @doc "`fix_guest_email` – a host's corrected address for one guest record."
  def fix_email(socket, %{"id" => id, "email" => email}) do
    with_host(socket, fn build, user_id ->
      case Participants.get_by_id(build.id, id) do
        %Participant{} = p ->
          with :ok <- invite_budget(build, user_id, {:email, email}),
               {:ok, fixed, sent} <- BounceFix.by_host(build, user_id, p, email) do
            {:ok, %{"id" => fixed.id, "email" => fixed.email, "sent" => sent}}
          else
            {:error, code, words} -> {:error, %{code: code, message: words}}
          end

        _ ->
          {:error, %{code: "not_found", message: "They're no longer on the list."}}
      end
    end)
  end

  def fix_email(socket, _params),
    do: {:reply, {:error, %{code: "invalid", message: "Missing who or the address"}}, socket}

  @doc "`fix_my_email` – a guest corrects the address they gave, from their event's notice."
  def fix_my_email(socket, %{"email" => email}) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    guest_id = socket.assigns[:guest_id]

    reply =
      cond do
        not is_binary(guest_id) ->
          {:error, %{code: "not_guest", message: "Your account's email is changed in your settings."}}

        not Autogenesis.SpamGuard.allow?({:fix_my_email, build.id, guest_id}, [{5, 3600}]) ->
          {:error, %{code: "rate_limited", message: "That's a few tries – give it a little while."}}

        true ->
          case BounceFix.by_guest(build, Participants.get(build.id, guest_id), email) do
            {:ok, fixed, _sent} -> {:ok, %{"email" => fixed.email}}
            {:error, code, words} -> {:error, %{code: code, message: words}}
          end
      end

    {:reply, reply, socket}
  end

  def fix_my_email(socket, _params),
    do: {:reply, {:error, %{code: "invalid", message: "Missing the address"}}, socket}

  @doc "The join reply's notice for a guest whose own address bounced, or nil."
  def bounce_notice(build, guest_id), do: BounceFix.notice(build, guest_id)

  # ── what People draws (hosts only) ──────────────────────────────────────

  @doc """
  The roster rows, with what only a host sees about a guest record: that the
  address bounced (`email_bounced`), that the host put them there by name
  (`added`), whether there is any way to reach them (`has_contact`), and the
  record's id so the fix or the contact can name it. Nothing for anyone else.
  """
  def with_reach(members, build, user_id) do
    if Writes.host?(user_id, build) do
      by_token = build.id |> Participants.list_joined() |> Map.new(&{&1.token, &1})
      # WHAT EACH ONE TOOK ON, and their short answers (walk, Journeys 35–36:
      # the meal train's list never said who had which night; the race's never
      # said a runner's wave). Read once for the list, hosts only like the rest.
      took = Autogenesis.Commitments.taken_by_key(build)
      answers = Autogenesis.Asks.short_lines(Autogenesis.Rsvps.list(build.id), Autogenesis.Asks.questions(decode_ast(build)))

      members
      |> Enum.map(fn
        %{"kind" => "participant", "user_id" => token} = m ->
          case Map.get(by_token, token) do
            %Participant{} = p ->
              m
              |> Map.put("participant_id", p.id)
              |> Map.put("email_bounced", Participant.bounced?(p))
              |> Map.put("added", Participant.named?(p))
              |> Map.put("has_contact", present?(p.email) or present?(p.phone))

            _ ->
              m
          end

        m ->
          m
      end)
      |> Enum.map(fn m ->
        key = to_string(m["user_id"] || "")

        m
        |> then(&if(took[key], do: Map.put(&1, "took", took[key]), else: &1))
        |> then(&if(answers[key], do: Map.put(&1, "answers_line", answers[key]), else: &1))
      end)
    else
      members
    end
  rescue
    _ -> members
  end

  @doc """
  Every bounced address on the event, for People's "Didn't arrive" group –
  invitations nobody could open and guests' own addresses alike. Hosts only;
  `[]` for anyone else.
  """
  def bounced_for(build, user_id) do
    if Writes.host?(user_id, build) do
      build.id
      |> Participants.bounced()
      |> Enum.map(fn p ->
        %{
          "id" => p.id,
          "name" => if(p.name == Participants.invitee_fallback_name(), do: nil, else: p.name),
          "email" => p.email,
          # "invited" (never opened it), "joined" (their own RSVP address) or
          # "added" (a contact the host gave) – the row's second line differs.
          "stage" =>
            cond do
              String.starts_with?(to_string(p.token), "pending:") -> "invited"
              Participant.named?(p) -> "added"
              true -> "joined"
            end
        }
      end)
    else
      []
    end
  rescue
    _ -> []
  end

  # ── shared ──────────────────────────────────────────────────────────────

  defp with_host(socket, fun) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    reply =
      if Writes.host?(user_id, build),
        do: fun.(build, user_id),
        else: {:error, %{code: "forbidden", message: "Only a host can change the list."}}

    {:reply, reply, socket}
  end

  # Only a send spends the budget; a name with no contact sends nothing.
  defp invite_budget(build, user_id, {:email, _}) do
    if Autogenesis.SpamGuard.allow?({:invite, build.id, user_id}, @invite_limits),
      do: :ok,
      else: {:error, "rate_limited", "That is a lot of invitations at once – give it a minute."}
  end

  defp invite_budget(_build, _user_id, _contact), do: :ok

  defp present?(s), do: is_binary(s) and s != ""

  defp decode_ast(%{raw_code: json}) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode_ast(_), do: %{}
end
