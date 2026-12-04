defmodule Autogenesis.EventDetails do
  @moduledoc """
  WHAT A DETAILS SAVE MUST DO BESIDES WRITING THE ROW, for every door.

  Two gates change what people already have when they flip, and both used to
  live only inside the channel's `set_event_details` handler – so the same
  switch changed through Mimi's `set_event_details` verb (`Manager`) wrote the
  column and skipped the consequence:

    * leaving RSVP approval: whoever was waiting is in, and the counts catch up;
    * turning "check photos first" ON: everything already on the wall keeps its
      place. Visibility IS an approval row, so without this batch the switch
      silently hides every picture that was visible a second ago.

  `settle/3` runs both after the row is written. It returns `:error` only when
  the photo batch failed, and in that case it has already put the switch back,
  so the caller tells the host nothing changed.
  """

  alias Autogenesis.Sandbox

  def settle(before, updated, actor_id) do
    # PUBLIC-MEMORIES-PLAN: a memory that just became public is news to the
    # friends of the people who hold it. Asked on the EFFECTIVE value, so a
    # change of who is shown the event moves it too when the host never set
    # the switch themselves.
    Autogenesis.PublicMemories.changed(before, updated, actor_id)

    # SETTINGS-PLAN §5: the chip-in gate holds answers the same way, so
    # leaving EITHER gate lets in whoever the gates still left no longer hold:
    # nobody while the other one is the approval gate (a host decides each),
    # everyone but the unpaid goers while chip-in still holds its spots.
    privacy_left? = Map.get(before, :guest_privacy) == "approval" and Map.get(updated, :guest_privacy) != "approval"
    chip_in_left? = Autogenesis.Payment.required?(before) and not Autogenesis.Payment.required?(updated)

    if (privacy_left? or chip_in_left?) and Map.get(updated, :guest_privacy) != "approval" do
      if Autogenesis.Payment.required?(updated),
        do: Autogenesis.Rsvps.approve_pending_but_unpaid(updated.id),
        else: Autogenesis.Rsvps.approve_all_pending(updated.id)

      AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(updated.id)
      Autogenesis.Rsvps.mirror_headcount(updated, ["internal"])
    end

    if Map.get(updated, :photo_approval) == true and Map.get(before, :photo_approval) != true do
      {already_there, _} = Autogenesis.Memories.partitioned(before)
      batch = Autogenesis.MemoryApprovals.approve_many(updated.id, Enum.map(already_there, &Map.get(&1, "id")), actor_id)

      if batch == :error do
        Sandbox.set_event_details(updated.id, %{"photo_approval" => false})
        :error
      else
        :ok
      end
    else
      :ok
    end
  end
end
