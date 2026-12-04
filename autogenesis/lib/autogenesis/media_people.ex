defmodule Autogenesis.MediaPeople do
  @moduledoc """
  WHO ADDED A PICTURE, as every photo surface draws it (owner, Sep 19 2026:
  "should be like a little avatar of the person, what can tap into their
  profile").

  One rule for the drop, the memory and the album, so no surface shows a face
  another hides:

    * a picture's row carries `by` – `%{"key", "name", "avatar"}` – whenever the
      viewer may see who is at that event: hosts always, everyone else by the
      event's own guest-list setting (`GuestPrivacy.list_allowed?/2`, the rule
      the roster and the RSVP names read). A viewer the host keeps from the
      guest list gets no `by`: a photograph must not be the way round it.
    * the name and avatar come through `MemberProfile`, the one gate on a
      person's facets; a withheld name is "Guest", no avatar is the client's
      initials.
    * `key` is the member key, so a tap opens the person card (itself gated
      server-side).
  """

  alias Autogenesis.Accounts.MemberProfile

  @doc "May this viewer see who is at the event?"
  def visible?(build, viewer_key) do
    host?(build, viewer_key) or Autogenesis.GuestPrivacy.list_allowed?(build, viewer_key)
  rescue
    _ -> false
  end

  @doc """
  The adders of `items` (raw memory rows, `"by"` intact) as this viewer may see
  them: `%{member_key => person}`, or `%{}` when they may see nobody.
  """
  def people(build, items, viewer_key) when is_list(items) do
    if visible?(build, viewer_key) do
      keys = items |> Enum.map(&key_of/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

      %{"caller_id" => caller(viewer_key), "build_id" => Map.get(build, :id)}
      |> MemberProfile.project_many(keys, ~w(name avatar))
      |> Map.new(fn {id, facets} -> {to_string(id), person(to_string(id), facets)} end)
      |> then(fn found -> Map.new(keys, &{&1, Map.get(found, &1) || person(&1, %{})}) end)
    else
      %{}
    end
  rescue
    _ -> %{}
  end

  def people(_, _, _), do: %{}

  @doc "`out` with the adder of `raw` added as `by`, when `people` has them."
  def put_by(out, raw, people) do
    case Map.get(people, key_of(raw)) do
      %{} = p -> Map.put(out, "by", p)
      _ -> out
    end
  end

  defp key_of(item), do: to_string(Map.get(item, "by") || "")

  defp person(key, facets) do
    facets = if is_map(facets), do: facets, else: %{}
    name = facets["name"] || facets[:name]
    avatar = facets["avatar"] || facets[:avatar]

    %{
      "key" => key,
      "name" => if(is_binary(name) and String.trim(name) != "", do: name, else: "Guest"),
      "avatar" => if(is_binary(avatar) and avatar != "", do: avatar)
    }
  end

  defp host?(build, viewer_key) do
    case Integer.parse(to_string(viewer_key || "")) do
      {uid, ""} -> Autogenesis.Sandbox.host?(build, uid)
      _ -> false
    end
  end

  defp caller(viewer_key) do
    case Integer.parse(to_string(viewer_key || "")) do
      {uid, ""} -> uid
      _ -> viewer_key
    end
  end
end
