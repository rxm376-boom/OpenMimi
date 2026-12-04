defmodule AutogenesisWeb.BuildChannel.CheckInDoor do
  @moduledoc """
  Helpers for BuildChannel's check-in and media handlers (Sep 16–17 2026).
  The handlers themselves stay in the parent file, in order; this holds what
  they share: the host door, the one write path, who hears about a change, and
  the telemetry. See Autogenesis.CheckIns.
  """
  alias Autogenesis.Sandbox

  def with_check_in_host(socket, fun) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    cond do
      not (is_integer(user_id) and AutogenesisWeb.BuildChannel.Writes.host?(user_id, build)) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can check people in."}}, socket}

      not Autogenesis.CheckIns.enabled?(build) ->
        {:reply, {:error, %{code: "off", message: "Check-in is off for this event – turn it on in Settings."}}, socket}

      true ->
        fun.(build, to_string(user_id))
    end
  end

  @doc """
  DAYS-AND-SLOTS-PLAN §A1: the door a host's call is about – the day they
  sent (a counted day, or 0 while there is one door), else the one that is on
  now. `:refused` for a day this door does not count (a screen left open
  across a settings change), so an arrival never lands on a day nobody asked
  for.
  """
  def day(build, params) do
    case params do
      %{"day" => d} when not is_nil(d) ->
        case Autogenesis.CheckIns.valid_day(build, d) do
          nil -> :refused
          n -> {:ok, n}
        end

      _ ->
        {:ok, Autogenesis.CheckIns.door_day(build)}
    end
  end

  def day_refused(socket),
    do: {:reply, {:error, %{code: "day", message: "That day's door isn't counted any more – pick another day."}}, socket}

  def record_check_in(socket, build, person, method, by, party, day \\ nil) do
    case Autogenesis.CheckIns.check_in(build, person, method, by, party, day) do
      {:ok, row, result} ->
        track_check_in("check_in_recorded", build, socket, %{
          "method" => method,
          "result" => to_string(result),
          "party" => row.party,
          "rsvp" => person["status"] || "none",
          "day" => row.day
        })

        if result == :new, do: check_in_changed(build, row.member_key)

        {:reply,
         {:ok,
          %{
            "result" => to_string(result),
            "person" => Map.merge(person, %{"check_in_id" => row.id, "party" => row.party, "checked_in_at" => DateTime.to_iso8601(row.inserted_at)}),
            "check_in" => Autogenesis.CheckIns.host_payload(build, row.day)
          }}, socket}

      _ ->
        {:reply, {:error, %{code: "invalid", message: "That didn't save – try again."}}, socket}
    end
  end

  # Everyone who needs to hear it: the other hosts' door screens, and the guest
  # themself, whose code turns into "You're checked in".
  def check_in_changed(build, member_key) do
    AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:check_in_changed, build.id, member_key})
  end

  def track_check_in(event, build, socket, props) do
    user_id = socket.assigns[:user_id]
    by = if AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build), do: "owner", else: "cohost"
    Autogenesis.Funnel.track(event, %{user_id: user_id, build_id: build.id, props: Map.put(props, "by", by)})
  end

  # MEDIA telemetry (Funnel, Sep 16 2026): who did it rides user_id when there
  # is an account; the props say which door and what happened.
  def track_media(event, build, user_id, props) do
    Autogenesis.Funnel.track(event, %{user_id: user_id, build_id: build.id, props: props})
  end
end
