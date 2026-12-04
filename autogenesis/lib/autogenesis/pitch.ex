defmodule Autogenesis.Pitch do
  @moduledoc """
  THE EVENT'S ONE LINE — the host's own sentence about what this is, read by
  the things that TRAVEL.

  THE PROBLEM. 26 of 84 templates seed a `pitch` and bind it to a multiline
  EditInline in the masthead, so the host writes one line and edits it in
  place: "Back room, our music, and a cake far too big for the number of us."
  Nothing outside the page ever read it. The invite said "You're invited to
  Birthday Party, Saturday 21 November. Tap in to RSVP and see the plan", and
  the chat preview said "An event on Mimi" — so the artifact that actually
  travels described the event WORSE THAN THE EVENT'S OWN PAGE DID, with the
  better sentence sitting one field away.

  Same shape as `agenda`, `claims`, `poll` and `memories`, and the same
  four-way test: the page keeps drawing and editing its own line, and the
  platform reads THROUGH a declaration rather than owning the text.

      "pitch": "pitch"

  A BARE TOP-LEVEL STATE KEY, the grammar `goal_target` and `outcome_source`
  already use — and like `outcome_source` the platform only READS it, so
  nothing it writes can collide with the host's edit.

  THE DECLARATION IS OPTIONAL because the corpus already agreed on a name: all
  26 call the key `pitch`, so an undeclared page whose `pitch` is a seeded
  string is read anyway, exactly as `memories.media` defaults to `image_url`.
  Declaring it is how a page that calls the key something else — three say
  `tagline` — says so.

  WHAT IT REFUSES, and why refusing costs nothing here: anything over
  @max_length is not a one line, and the honest answer is to fall back to the
  platform's own sentence rather than truncate somebody's writing mid-word. A
  pitch is also flattened to a single line before it leaves, because the
  EditInline that writes it is `multiline: true` and a newline inside an OG
  description breaks the preview.
  """

  alias Autogenesis.Sandbox

  # The corpus's longest is 154. 200 leaves room without admitting a paragraph.
  @max_length 200

  @doc """
  The event's one line, or nil.

  nil for a page that declares nothing and seeds no `pitch`, which is most of
  them — and the callers all treat nil as "carry on with the platform's own
  sentence", so a page without one is exactly as it was.
  """
  def of(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)

    case key_for(ast) do
      nil ->
        nil

      key ->
        state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})

        # The LIVE value first and the seed behind it: the host's edit lands in
        # the store, and a page whose mount has not run yet still has its
        # declared line rather than nothing.
        case clean(Map.get(state, key)) || clean(Map.get(Map.get(ast, "state", %{}), key)) do
          nil -> nil
          text -> text
        end
    end
  rescue
    _ -> nil
  end

  def of(_), do: nil

  @doc """
  The pure half — an AST in, the state key out, or nil. Public so the
  validator and the tests can ask the same question the reader asks, rather
  than a second spelling of it.
  """
  def key_for(%{} = ast) do
    case Map.get(ast, "pitch") do
      t when is_binary(t) ->
        case t |> String.trim() |> String.replace_prefix("$state.", "") do
          "" -> nil
          key -> key
        end

      _ ->
        # UNDECLARED: the corpus's own name, and only when it is seeded as a
        # non-empty string. A page that seeds `pitch` as something else is not
        # making this claim and is left alone.
        case Map.get(ast, "state") do
          %{"pitch" => v} -> if clean(v), do: "pitch", else: nil
          _ -> nil
        end
    end
  end

  def key_for(_), do: nil

  @doc """
  One line, trimmed, or nil — the whole of what makes a stored value usable
  off the page. Public because `description/4` and `invite_text/4` are pure
  and their tests hand them a string directly.
  """
  def clean(v) when is_binary(v) do
    text =
      v
      |> String.replace(~r/\s+/u, " ")
      |> String.trim()

    cond do
      text == "" -> nil
      String.length(text) > @max_length -> nil
      true -> text
    end
  end

  def clean(_), do: nil

  @doc "The cap, so the validator and the doctrine quote one number."
  def max_length, do: @max_length

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}
end
