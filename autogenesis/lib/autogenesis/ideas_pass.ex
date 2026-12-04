defmodule Autogenesis.IdeasPass do
  @moduledoc """
  IDEAS THAT FIT THE EVENT (owner, Sep 23 2026, after the create walk).

  The desk's Ideas and "Make it yours" offer blocks a host might add. Until
  this pass they came from a TABLE: the capability catalog ranked by the
  event's archetype (`CapabilityCards.for_build/1`). A table knows that an
  event is a "gathering"; it cannot know that this gathering is twelve friends
  at a potluck or an office Secret Santa – so both were offered "Cap the spots
  with a waitlist", and the Secret Santa a scoreboard. The owner: "the ideas
  dont fit the event", and a themed event should be offered media.

  So one small call, on every new event, READS THE EVENT and answers three
  things, all from closed vocabulary except the theme's own words:

    * `cards` – up to #{6} catalog ids that fit THIS event, best first. The
      schema's enum is the catalog, so nothing outside it can come back;
    * `theme` – what the event is dressed as or built around, when it has
      one ("Harry Potter", "90s hip-hop", "Día de los Muertos"), else nil;
    * `media` – with a theme, up to #{2} MEDIA ideas written for it: one of
      the three MediaCard cards, a host-facing title and blurb naming the
      theme, and the builder request that makes it.

  WHERE IT RUNS: beside the words pass (`AI.run_generation_body/6`), in its
  own process, so it costs the create path nothing it was not already waiting
  on. It writes `builds.ideas` itself. The page is handed over when BOTH
  passes are done (owner, Sep 25 2026 – LLM-CALLS-PLAN B): nothing about the
  page may change after the host first sees it, and the two normally finish
  together (`copy_ms` / `ideas_ms` on the cost row keep that checked). The wait
  is capped at eight seconds; a failure or a timeout leaves `ideas` nil, and
  the event keeps the catalog ranking every older event has.

  WHAT IT DOES NOT DECIDE: whether a card can go on THIS PAGE. That stays
  `Shape.additions_for/2`'s (already there, needs collections, incoherent on
  this time shape) – the pass only says what fits the occasion.

  HOST-FACING WORDS ONLY. The titles and blurbs are shown to the host on an
  idea they may tap; a guest never sees them. The request goes to the page
  builder, like every card's own prompt, and is looked up server-side by the
  card id – a client can never send one.

  Kill switch: `config :autogenesis, :ideas_pass, false`.
  """

  require Logger

  alias Autogenesis.CapabilityCards

  @max_cards 6
  @max_media 2
  @media_cards ~w(event_playlist must_watch song_of_the_moment)
  @title_max 60
  @blurb_max 120
  @request_max 400
  @theme_max 60

  def enabled?, do: Application.get_env(:autogenesis, :ideas_pass, true)

  @doc "The catalog cards a themed media idea may be."
  def media_cards, do: @media_cards

  @doc "How many catalog ideas the pass may name."
  def max_cards, do: @max_cards

  @doc """
  Read the event and answer. `facts` is `CopyPass.facts_from_build/1`'s map
  plus what the setup facts hold (`:capacity`, `:cost`, `:audience`,
  `:channel`). Returns `{:ok, ideas, usage}` or `:error`; never raises.
  """
  def run(facts) when is_map(facts) do
    tool = %{
      name: "event_ideas",
      description: "Which ideas fit this event, its theme, and media ideas for the theme.",
      input_schema: schema()
    }

    case Autogenesis.AI.tool_call(system_prompt(), user_message(facts), tool,
           max_tokens: 900,
           model: Autogenesis.AI.intake_model(:generate),
           cache: true,
           receive_timeout: 20_000
         ) do
      {:ok, %{} = input, usage} -> {:ok, normalize(input), usage}
      _ -> :error
    end
  rescue
    e ->
      Logger.warning("IdeasPass.run failed: #{Exception.message(e)}")
      :error
  end

  def run(_), do: :error

  @doc """
  What `run/1` would send for these facts – the instructions, the event and
  the answer's shape – without sending it. For answering the pass ahead of
  time, where the event is known in advance (a gallery template's own
  ideas, `Autogenesis.TemplateExtras`); the answer then goes through
  `normalize/1` like any other.
  """
  def request(facts) when is_map(facts),
    do: %{system: system_prompt(), user: user_message(facts), schema: schema()}

  @doc """
  The model's answer, made safe to store: unknown or repeated ids dropped, the
  lists capped, text trimmed and capped, em dashes turned to en dashes (house
  style), a media idea without its three strings dropped whole, and no media
  at all without a theme. Public for the tests.
  """
  def normalize(input) when is_map(input) do
    known = MapSet.new(CapabilityCards.all(), & &1.id)
    theme = input |> Map.get("theme") |> text(@theme_max)

    media =
      if theme do
        input
        |> Map.get("media")
        |> List.wrap()
        |> Enum.flat_map(fn
          %{"card" => card} = m when card in @media_cards ->
            with t when is_binary(t) <- text(m["title"], @title_max),
                 b when is_binary(b) <- text(m["blurb"], @blurb_max),
                 r when is_binary(r) <- text(m["request"], @request_max) do
              [%{"card" => card, "title" => t, "blurb" => b, "request" => r}]
            else
              _ -> []
            end

          _ ->
            []
        end)
        |> Enum.uniq_by(& &1["card"])
        |> Enum.take(@max_media)
      else
        []
      end

    themed = MapSet.new(media, & &1["card"])

    cards =
      input
      |> Map.get("cards")
      |> List.wrap()
      |> Enum.filter(&(is_binary(&1) and MapSet.member?(known, &1)))
      # A card the theme already wrote an idea for is offered once, as that.
      |> Enum.reject(&MapSet.member?(themed, &1))
      |> Enum.uniq()
      |> Enum.take(@max_cards)

    %{"cards" => cards, "theme" => theme, "media" => media}
  end

  def normalize(_), do: %{"cards" => [], "theme" => nil, "media" => []}

  @doc "The themed media idea stored for `card_id` on this build, or nil."
  def media_for(%{ideas: %{"media" => media}}, card_id) when is_list(media),
    do: Enum.find(media, &(is_map(&1) and &1["card"] == card_id))

  def media_for(_build, _card_id), do: nil

  defp text(s, max) when is_binary(s) do
    case s |> String.replace("—", "–") |> String.trim() do
      "" -> nil
      t -> if String.length(t) > max, do: nil, else: t
    end
  end

  defp text(_, _), do: nil

  defp schema do
    %{
      "type" => "object",
      "properties" => %{
        "cards" => %{
          "type" => "array",
          "items" => %{"type" => "string", "enum" => Enum.map(CapabilityCards.all(), & &1.id)},
          "maxItems" => @max_cards,
          "description" =>
            "Ideas from THE CATALOG that fit THIS event, best first. Only ones its host would plausibly add. Fewer is better than a stretch; [] when nothing fits."
        },
        "theme" => %{
          "type" => "string",
          "description" =>
            "The event's theme in a few words, per THEME. Empty string when it has none."
        },
        "media" => %{
          "type" => "array",
          "maxItems" => @max_media,
          "description" => "Only with a theme: media ideas written for it, per MEDIA. [] without one.",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "card" => %{"type" => "string", "enum" => @media_cards},
              "title" => %{"type" => "string", "description" => "The idea as the host sees it, naming the theme. Under #{@title_max} characters."},
              "blurb" => %{"type" => "string", "description" => "One short line on what guests get. Under #{@blurb_max} characters."},
              "request" => %{"type" => "string", "description" => "The instruction to the page builder that adds it, naming the theme."}
            },
            "required" => ["card", "title", "blurb", "request"]
          }
        }
      },
      "required" => ["cards", "theme", "media"]
    }
  end

  defp system_prompt do
    catalog =
      Enum.map_join(CapabilityCards.all(), "\n", fn c -> "- #{c.id}: #{c.title} – #{c.blurb}" end)

    """
    You suggest what a host might add to their event page. The page already
    exists; these are optional extras the host can tap to add. You pick them
    from a fixed catalog, and – when the event has a theme – write a couple of
    media ideas for it.

    THE CATALOG (id: what it is)
    #{catalog}

    PICKING CARDS
    - Pick only ideas THIS host, for THIS occasion, would plausibly add. Read
      the sentence: twelve friends at a potluck, an office gift swap and a
      pickup game want different things.
    - A scoreboard, bracket or quiz only when the event is a game, a contest or
      a tournament. A waitlist only when spots are limited or the event is open
      to the public. Splitting costs only when people are sharing expenses. A
      date or slot poll only when the date is not settled.
    - Best fit first. Fewer is better than a stretch; an empty list is a fine
      answer.

    THEME
    - A theme is what the event is dressed as or built around beyond its
      activity: a film, show, book, game, band, artist, genre, era, holiday,
      season or culture ("Harry Potter", "90s hip-hop", "Friendsgiving",
      "Día de los Muertos", "Studio Ghibli"). A bare activity (a potluck,
      pickup basketball, a book club) has none – answer "".
    - Name it the way a guest would, in a few words.

    MEDIA (only with a theme)
    - One or two ideas, each one of: event_playlist (a playlist for the
      night), must_watch (a video on the page), song_of_the_moment (one song).
      Choose what the theme is actually made of: a film or show suits a video
      or its soundtrack; a band, artist or era suits a playlist.
    - The title names the theme ("A Studio Ghibli soundtrack for the night"),
      the blurb says what guests get, and the request tells the page builder
      what to add and that the host will paste the link.
    - Never invent a link, a track or a video title.

    Write the title, the blurb and the request in the LANGUAGE given below –
    the language of the host's sentence – never another. En dashes, never em
    dashes.
    """
  end

  defp user_message(facts) do
    lines =
      [
        {"The host's sentence", facts[:prompt]},
        {"Title", facts[:title]},
        {"Shape", facts[:archetype]},
        {"When", facts[:date]},
        {"Where", facts[:place]},
        {"Spots", facts[:capacity]},
        {"Cost each", facts[:cost]},
        {"Who can see it", facts[:audience]},
        {"Online or in person", facts[:channel]},
        # ALWAYS said (the walk, Sep 23 2026): CopyPass leaves English unsaid,
        # and with no line here the model wrote an English sentence's ideas in
        # Spanish.
        {"Language", facts[:language] || "English"}
      ]
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Enum.map_join("\n", fn {k, v} -> "#{k}: #{v}" end)

    "THE EVENT\n" <> lines
  end
end
