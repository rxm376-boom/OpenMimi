defmodule Autogenesis.DemoDataValidator do
  @moduledoc """
  Rejects placeholder rows seeded into a generated app's `state`.

  "NO DEMO DATA" has been doctrine for a long time and it kept shipping anyway,
  for a structural reason: the exemplars ARE allowed demo rows (they double as
  gallery previews), the prompt says so in the same breath it forbids them
  ("templates are GALLERY PREVIEWS and are allowed that. YOUR builds follow NO
  DEMO DATA"), and a model imitates what it can SEE over what it is told. Prose
  cannot win that argument. Nothing enforced it, so a Commander tracker shipped
  seeded with Player 1 … Player 4 and the first thing every real user had to do
  was delete four strangers.

  This is the enforcement half. It runs only on generated ASTs — `Templates`
  materializes through AstMacros → Vibes → AstRepair → hoist_content and never
  through ValidatorSuite, so exemplars stay exempt by construction, which is
  exactly the asymmetry the doctrine already describes.

  DELIBERATELY NARROW. The cost of a false positive here is a real app losing
  legitimately-requested seed rows, which is worse than a stray placeholder, so
  every rule below needs corroboration before it fires:

    * Enumerated placeholders ("Player 1", "Item 2", "Task 3") must appear at
      least TWICE in the same array, and the rows must carry at least three
      fields. That clears the two shapes that look similar but are real:
      structural scalars (`["Court 1","Court 2"]` for a four-court booker — a
      list of strings, not records) and a thin lookup row that happens to be
      numbered. A four-field record with a person-shaped name is a fixture.

    * The noun list is closed and generic — the words a model reaches for when
      it needs a name and has none. A domain noun the USER named ("Lane 1",
      "Bay 2", "Table 4") is not on it, because those are usually the actual
      subject of the app.

    * Lorem ipsum fires on sight. There is no legitimate use.

  Not covered on purpose: personas like "Alice"/"Bob". They are the classic
  fixture names AND they are ordinary human names, with no signal to separate
  the cases. Flagging them would fail a real family app.
  """

  # Generic nouns a generator substitutes for a name it doesn't have. Domain
  # nouns are excluded — see the moduledoc.
  @placeholder_nouns ~w(
    player item task person people user member example sample test
    product option team row entry thing guest name category
    project client customer contact event note goal habit
  )

  # "Player 1", "Item #2", "Sample Item 3", "Test User 2". The optional second
  # noun matters: a model that has been told not to write "Item 1" writes
  # "Sample Item 1", which is the same fixture wearing a hat.
  @noun_alt Enum.join(@placeholder_nouns, "|")
  @enumerated ~r/^(#{@noun_alt})(\s+(#{@noun_alt}))?\s*[#-]?\s*\d+$/i

  # Fields that carry a row's human label. A placeholder in one of these is a
  # fixture; the same string buried in a `notes` field is not worth a rebuild.
  @label_fields ~w(name title label description text player person member)

  # A row this thin is structure (a lookup, an enum, a config pair), not a
  # fabricated record.
  @min_row_fields 3

  # One numbered row can be intentional ("Round 1"); a run of them is a fixture.
  @min_matches 2

  @spec validate(map()) :: :ok | {:error, [String.t()]}
  def validate(ast) when is_map(ast) do
    state = Map.get(ast, "state")

    errors =
      case state do
        s when is_map(s) -> Enum.flat_map(s, fn {key, value} -> check_key(key, value) end)
        _ -> []
      end

    case Enum.uniq(errors ++ lorem_errors(ast)) do
      [] -> :ok
      list -> {:error, list}
    end
  end

  def validate(_), do: :ok

  defp check_key(key, value) when is_list(value) do
    rows = Enum.filter(value, &(is_map(&1) and map_size(&1) >= @min_row_fields))
    samples = rows |> Enum.flat_map(&placeholder_labels/1) |> Enum.uniq()

    if length(samples) >= @min_matches do
      [
        "\"state\".\"#{key}\" ships #{length(rows)} pre-filled row(s) that are placeholders, not data " <>
          "(#{samples |> Enum.take(4) |> Enum.map_join(", ", &"\"#{&1}\"")}). Templates carry demo rows " <>
          "because they double as gallery previews; a generated app must NOT — the first thing every real " <>
          "user does is delete the strangers, and on a shared app they are visible to the whole group " <>
          "before anyone touches it. Seed \"#{key}\" as [] and let the app's own add/create flow fill it. " <>
          "The empty state is the first-run experience: give the list/grid an `empty` " <>
          "({\"icon\":…,\"title\":…,\"subtitle\":…}) that names what to add and points at the control that " <>
          "adds it. Keep genuinely structural seeds (category lists, option sets, a fixed set of " <>
          "rounds/slots the app is ABOUT) — this is about fabricated records only."
      ]
    else
      []
    end
  end

  defp check_key(_key, _value), do: []

  defp placeholder_labels(row) do
    row
    |> Enum.filter(fn {k, v} ->
      is_binary(v) and String.downcase(to_string(k)) in @label_fields and
        Regex.match?(@enumerated, String.trim(v))
    end)
    |> Enum.map(fn {_k, v} -> String.trim(v) end)
  end

  defp lorem_errors(ast) do
    if ast |> inspect(limit: :infinity, printable_limit: :infinity) |> String.downcase() =~
         "lorem ipsum" do
      [
        "The AST contains lorem ipsum placeholder text. Write the real copy this app needs — a heading, " <>
          "a subtitle, an empty-state line — or drop the node. Lorem ipsum ships to users verbatim."
      ]
    else
      []
    end
  end
end
