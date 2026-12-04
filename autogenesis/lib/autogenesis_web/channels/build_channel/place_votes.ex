defmodule AutogenesisWeb.BuildChannel.PlaceVotes do
  @moduledoc """
  THE PLACE VOTE'S WRITES (owner, Sep 25 2026 – `Autogenesis.PlaceVote`): put
  a place up, vote (or take a vote back), take a suggestion down, and the
  host's lock-in. The handlers stay in `AutogenesisWeb.BuildChannel`, in
  order (CLEANUP-PLAN §7); these are their bodies.

  The same standing as a DatePoll's writes, on purpose: the collection must be
  one a PlaceVote on the page declares (the closed allowlist of every platform
  component write), identity is the socket's and never the client's, the rate
  guard applies, a guest on the link gives a NAME and an EMAIL before their
  first suggestion or vote (they hear which place is picked), taking part is
  recorded only after the write landed, and nothing is written once the place
  is settled.
  """

  alias Autogenesis.{Collections, PlaceVote, Sandbox}
  alias AutogenesisWeb.BuildChannel.{Access, Components, Hosting, Support, Writes}

  @doc "Put a place up for the vote."
  def suggest(socket, collection, place) do
    with {:ok, build, ast, collection} <- door(socket, collection, :add) do
      member = member_id(socket)

      case PlaceVote.suggestion(Collections.list(build.id, collection), member, socket.assigns[:caller_name], place) do
        {:ok, row} ->
          track("place_vote_suggested", build, socket, %{"picked" => is_map(place)})

          socket
          |> Writes.run_component_write(build, ast, %{"type" => "collection_insert", "collection" => collection, "value_source" => row})
          |> Writes.record_if_ok(socket, build)

        {:error, msg} ->
          {:reply, {:error, %{message: msg}}, socket}
      end
    end
  end

  @doc "Vote for a place (`on`), or take the vote back. One vote per person."
  def vote(socket, collection, option, on?) do
    with {:ok, build, ast, collection} <- door(socket, collection, if(on?, do: :add, else: :take_back)) do
      member = member_id(socket)
      key = PlaceVote.vote_key(member)

      cond do
        on? and not option_exists?(build, collection, option) ->
          {:reply, {:error, %{message: "That place isn't on the list any more."}}, socket}

        on? ->
          track("place_vote_cast", build, socket, %{})

          action = %{
            "type" => "collection_upsert",
            "collection" => collection,
            "match_key" => "voter_key",
            "match_value" => key,
            "value_source" => %{"kind" => "vote", "option" => to_string(option), "voter_key" => key, "name" => socket.assigns[:caller_name] || "Guest"}
          }

          socket
          |> Writes.run_component_write(build, ast, action)
          |> Writes.record_if_ok(socket, build)

        true ->
          Writes.run_component_write(socket, build, ast, %{
            "type" => "collection_delete",
            "collection" => collection,
            "match" => %{"voter_key" => key},
            "own_only" => true
          })
      end
    end
  end

  @doc """
  Take a place off the list. A host may take any; a guest only their own, and
  only while nobody else has voted for it – taking away a place other people
  picked would take their votes with it.
  """
  def remove(socket, collection, option) do
    with {:ok, build, ast, collection} <- door(socket, collection, :take_back) do
      member = to_string(member_id(socket))
      host? = Writes.host?(member_id(socket), build)
      rows = Collections.list(build.id, collection)
      {options, votes} = PlaceVote.split(rows)
      row = Enum.find(options, &(to_string(&1["id"]) == to_string(option)))
      others = Enum.count(votes, &(to_string(&1["option"]) == to_string(option) and PlaceVote.member_of(&1) != member))

      cond do
        is_nil(row) ->
          {:reply, {:ok, %{}}, socket}

        not host? and PlaceVote.member_of(row) != member ->
          {:reply, {:error, %{code: "forbidden", message: "Only the person who put it up, or a host, can take it off."}}, socket}

        not host? and others > 0 ->
          {:reply, {:error, %{message: "Other people have voted for it – ask a host to take it off."}}, socket}

        true ->
          track("place_vote_removed", build, socket, %{"by" => if(host?, do: "host", else: "guest")})

          Writes.run_component_write(socket, build, ast, %{
            "type" => "sequence",
            "steps" => [
              %{"type" => "collection_delete", "collection" => collection, "match" => %{"id" => to_string(option)}},
              %{"type" => "collection_delete", "collection" => collection, "match" => %{"option" => to_string(option)}}
            ]
          })
      end
    end
  end

  @doc """
  THE HOST'S LOCK-IN: the place becomes the event's own venue, written through
  `Sandbox.set_event_details/2` – the details sheet's writer – so the change
  notice, the calendar revision, the map and the day-before push all follow
  from the one write. The vote then comes off the page (`GroupPicks.sync/3`).
  """
  def lock(socket, collection, option) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    ast = Support.decode_ast(build)
    collection = String.trim(to_string(collection))

    cond do
      not Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can settle the place."}}, socket}

      collection not in PlaceVote.collections(ast) ->
        {:reply, {:error, %{code: "invalid", message: "This event has no place vote with that name."}}, socket}

      true ->
        case PlaceVote.place_for(build, collection, option) do
          {:ok, place} ->
            attrs = %{"location" => %{"name" => place.venue, "address" => place.address, "lat" => place.lat, "lon" => place.lon}}

            case Sandbox.set_event_details(build.id, attrs) do
              {:ok, updated} ->
                Components.broadcast_build(build.id, {:details_changed, updated})
                Autogenesis.GroupPicks.sync(build.id, socket.assigns[:user_id], confirm_retract: true)
                Components.push_draft_if_open(build.id)
                track("place_vote_locked", build, socket, %{})

                {:reply, {:ok, Map.merge(%{"venue" => place.venue}, Hosting.announce_reply(build, updated))}, socket}

              _ ->
                {:reply, {:error, %{message: "Couldn't settle the place – try again."}}, socket}
            end

          :error ->
            {:reply, {:error, %{message: "That place isn't on the list any more."}}, socket}
        end
    end
  end

  # ── the door every write goes through ─────────────────────────────────────

  # `:add` (a suggestion or a vote) asks a guest on the link for a name and an
  # email; `:take_back` asks nothing – taking something back is never gated.
  defp door(socket, collection, kind) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    ast = Support.decode_ast(build)
    collection = String.trim(to_string(collection))
    guard = Access.spam_guard(socket, build, :dispatch)

    cond do
      is_nil(member_id(socket)) ->
        {:reply, {:error, %{code: "forbidden", message: "Join the event to vote on the place."}}, socket}

      not Access.still_admitted?(build, socket) ->
        AutogenesisWeb.BuildChannel.Members.refuse_closed(socket)

      collection not in PlaceVote.collections(ast) ->
        {:reply, {:error, %{code: "invalid", message: "This event has no place vote with that name."}}, socket}

      kind == :add and not PlaceVote.open?(build) ->
        {:reply, {:error, %{code: "settled", message: "The place is already settled."}}, socket}

      # A NAME AND AN EMAIL, as for a date vote (owner, Sep 25 2026): "haven't
      # voted" needs real people, and a voter hears which place is picked.
      kind == :add and Access.unnamed_guest?(socket, build.id) ->
        Access.gate_refused(socket, "place_vote", "name", "Add your name so the host knows who picked it.")

      kind == :add and Access.link_guest?(socket) and not Access.reachable_guest?(socket, build.id) ->
        Access.gate_refused(socket, "place_vote", "email", "Leave an email so you hear which place is picked.")

      match?({:error, _}, guard) ->
        {:error, msg} = guard
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      true ->
        {:ok, build, ast, collection}
    end
  end

  defp option_exists?(build, collection, option) do
    {options, _} = build.id |> Collections.list(collection) |> PlaceVote.split()
    Enum.any?(options, &(to_string(&1["id"]) == to_string(option)))
  end

  defp member_id(socket), do: socket.assigns[:user_id] || socket.assigns[:guest_id]

  defp track(event, build, socket, props) do
    Autogenesis.Funnel.track(event, %{
      user_id: if(is_integer(socket.assigns[:user_id]), do: socket.assigns[:user_id]),
      build_id: build.id,
      props: Map.put(props, "host", Writes.host?(member_id(socket), build))
    })
  end
end
