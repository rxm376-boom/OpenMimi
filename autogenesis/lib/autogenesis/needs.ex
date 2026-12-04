defmodule Autogenesis.Needs do
  @moduledoc """
  CARE-PLAN §1 — NEEDS: what a guest eats and what access they require.
  The one SLOW-CHANGING fact an event must take care of (owner rule:
  profile primitives are permanent-ish facts — who you're bringing and how
  you're getting there change per event and stay on the page).

  A CLOSED vocabulary on purpose: the manager reasons over keys ("2
  vegetarian, 0 vegetarian mains claimed"), never over prose. `other` pairs
  with the note. Shape, identical on the account, the participant row and
  the per-event RSVP copy:

      %{"dietary" => ["vegetarian", "nut_allergy"],
        "access"  => ["step_free"],
        "note"    => "severe – no cross-contamination"}

  PRIVACY. Health-adjacent, so a need is `:mediated` in CapabilityPolicy:
  names next to needs reach HOSTS only (the RSVP payload's `people`, gated
  in GuestPrivacy), the page gets COUNTS only, blasts and the .ics never
  carry it, and the capture step says so.
  """

  @dietary ~w(vegetarian vegan pescatarian gluten_free dairy_free nut_allergy
              shellfish_allergy halal kosher no_alcohol other)
  @access ~w(step_free seating quiet_space sign_language large_print service_animal other)
  @note_max 200

  @labels %{
    "vegetarian" => "Vegetarian",
    "vegan" => "Vegan",
    "pescatarian" => "Pescatarian",
    "gluten_free" => "Gluten-free",
    "dairy_free" => "Dairy-free",
    "nut_allergy" => "Nut allergy",
    "shellfish_allergy" => "Shellfish allergy",
    "halal" => "Halal",
    "kosher" => "Kosher",
    "no_alcohol" => "No alcohol",
    "step_free" => "Step-free access",
    "seating" => "Needs seating",
    "quiet_space" => "Quiet space",
    "sign_language" => "Sign language",
    "large_print" => "Large print",
    "service_animal" => "Service animal",
    "other" => "Other"
  }

  # ── the DISH side ──────────────────────────────────────────────────────────
  #
  # DOCTRINE-AUDIT §10a. A need is a fact about a PERSON; these are facts about
  # a PLATE, and the two are not the same vocabulary because the semantics
  # invert: a guest is "nut_allergy", a dish is "nut_free". Declared through the
  # claims pointer's "diet" field, which is the only sanctioned dietary input on
  # a page -- the ban in the doctrine is about collecting a GUEST's needs, which
  # the Rsvp owns.
  #
  # This table replaced a word-match. `Watchers.coverage/3` used to ask whether a
  # diet word appeared anywhere in the claim row's text, which read a negation as
  # a match ("not vegetarian" contains "vegetarian") and missed every dish nobody
  # thought to label.
  @dish ~w(vegetarian vegan pescatarian gluten_free dairy_free nut_free
           shellfish_free halal kosher alcohol_free)

  @dish_labels %{
    "vegetarian" => "Vegetarian",
    "vegan" => "Vegan",
    "pescatarian" => "Pescatarian",
    "gluten_free" => "Gluten-free",
    "dairy_free" => "Dairy-free",
    "nut_free" => "Nut-free",
    "shellfish_free" => "Shellfish-free",
    "halal" => "Halal",
    "kosher" => "Kosher",
    "alcohol_free" => "Alcohol-free"
  }

  # Which DISH tags satisfy a guest NEED. Wider than identity in the places
  # where one property implies another -- a vegan dish feeds a vegetarian and
  # someone avoiding dairy; it does not work the other way round.
  #
  # "other" is deliberately absent: it always pairs with a free-text note, so
  # nothing can automatically satisfy it and the host has to read the note.
  @satisfied_by %{
    "vegetarian" => ~w(vegetarian vegan),
    "vegan" => ~w(vegan),
    "pescatarian" => ~w(pescatarian vegetarian vegan),
    "gluten_free" => ~w(gluten_free),
    "dairy_free" => ~w(dairy_free vegan),
    "nut_allergy" => ~w(nut_free),
    "shellfish_allergy" => ~w(shellfish_free),
    "halal" => ~w(halal),
    "kosher" => ~w(kosher),
    "no_alcohol" => ~w(alcohol_free)
  }

  @doc "The DISH vocabulary (what a plate can claim to be), in display order."
  def dish, do: @dish

  @doc "Human label for a dish tag."
  def dish_label(tag), do: Map.get(@dish_labels, to_string(tag), to_string(tag))

  @doc """
  The dish tags that satisfy a guest need. `[]` for a need nothing can
  automatically answer ("other", every access need).
  """
  def satisfied_by(need), do: Map.get(@satisfied_by, to_string(need), [])

  @doc """
  Tolerantly read a row's declared dish tags into canonical keys.

  A generated row may hold a list, a comma/slash-separated string, or display
  labels ("Gluten-free", "nut free"); anything outside the vocabulary is
  dropped rather than guessed at. Never raises.
  """
  def normalize_dish(nil), do: []

  def normalize_dish(v) when is_binary(v),
    do: v |> String.split(~r/[,;\/|]/) |> normalize_dish()

  def normalize_dish(list) when is_list(list) do
    list
    |> Enum.filter(&(is_binary(&1) or is_atom(&1)))
    |> Enum.map(&canonical_dish/1)
    |> Enum.filter(&(&1 in @dish))
    |> Enum.uniq()
  end

  def normalize_dish(_), do: []

  defp canonical_dish(v) do
    v
    |> to_string()
    |> String.downcase()
    |> String.trim()
    |> String.replace(~r/[\s\-]+/, "_")
  end

  @doc "The dietary vocabulary, in display order."
  def dietary, do: @dietary

  @doc "The access vocabulary, in display order."
  def access, do: @access

  @doc "Human label for a key."
  def label(key), do: Map.get(@labels, to_string(key), to_string(key))

  @doc "The vocabulary as the client renders it: [{group, key, label}]."
  def vocabulary do
    Enum.map(@dietary, &%{"group" => "dietary", "key" => &1, "label" => label(&1)}) ++
      Enum.map(@access, &%{"group" => "access", "key" => &1, "label" => label(&1)})
  end

  @doc """
  Normalize any client/stored shape into the canonical map, dropping
  unknown keys and blanks. `%{}` when nothing is set. Never raises.
  """
  def normalize(%{} = m) do
    dietary = pick(m["dietary"] || m[:dietary], @dietary)
    access = pick(m["access"] || m[:access], @access)

    note =
      case m["note"] || m[:note] do
        s when is_binary(s) ->
          s |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "") |> String.trim() |> String.slice(0, @note_max)

        _ ->
          ""
      end

    %{}
    |> put_if(dietary != [], "dietary", dietary)
    |> put_if(access != [], "access", access)
    |> put_if(note != "", "note", note)
  end

  def normalize(_), do: %{}

  defp pick(list, vocab) when is_list(list) do
    list |> Enum.map(&to_string/1) |> Enum.filter(&(&1 in vocab)) |> Enum.uniq()
  end

  defp pick(_, _), do: []

  defp put_if(map, true, k, v), do: Map.put(map, k, v)
  defp put_if(map, false, _k, _v), do: map

  @doc "Anything set at all?"
  def any?(%{} = m), do: normalize(m) != %{}
  def any?(_), do: false

  @doc """
  The remembered needs of a member (account id | participant token) — the
  RSVP step's prefill. `%{}` when none.
  """
  def for_member(build_id, member_key) do
    case Integer.parse(to_string(member_key)) do
      {uid, ""} ->
        case Autogenesis.Repo.get(Autogenesis.Accounts.User, uid) do
          %{needs: n} -> normalize(n)
          _ -> %{}
        end

      _ ->
        case Autogenesis.Participants.get(build_id, to_string(member_key)) do
          %{needs: n} -> normalize(n)
          _ -> %{}
        end
    end
  rescue
    _ -> %{}
  end

  @doc """
  Remember `needs` on the member's profile (account) or participant row —
  the "Remember for next time" toggle. Best-effort.
  """
  def remember(build_id, member_key, needs) do
    clean = normalize(needs)

    case Integer.parse(to_string(member_key)) do
      {uid, ""} ->
        with %Autogenesis.Accounts.User{} = u <- Autogenesis.Repo.get(Autogenesis.Accounts.User, uid) do
          u |> Ecto.Changeset.change(needs: clean) |> Autogenesis.Repo.update()
        end

      _ ->
        with %Autogenesis.Sandbox.Participant{} = p <-
               Autogenesis.Participants.get(build_id, to_string(member_key)) do
          p |> Ecto.Changeset.change(needs: clean) |> Autogenesis.Repo.update()
        end
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Aggregate a list of needs maps into counts per key: %{"vegetarian" => 2,
  "step_free" => 1}. The page's planning signal — names nobody.
  """
  def aggregate(list) when is_list(list) do
    list
    |> Enum.map(&normalize/1)
    |> Enum.flat_map(fn m -> (m["dietary"] || []) ++ (m["access"] || []) end)
    |> Enum.frequencies()
  end

  def aggregate(_), do: %{}

  @doc ~S|One host-facing line: "2 vegetarian · 1 nut allergy · 1 step-free".|
  def summary(counts) when is_map(counts) and map_size(counts) > 0 do
    (@dietary ++ @access)
    |> Enum.uniq()
    |> Enum.filter(&Map.has_key?(counts, &1))
    |> Enum.map(fn k -> "#{counts[k]} #{String.downcase(label(k))}" end)
    |> Enum.join(" · ")
  end

  def summary(_), do: nil
end
