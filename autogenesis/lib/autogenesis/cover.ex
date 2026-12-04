defmodule Autogenesis.Cover do
  @moduledoc """
  THE EVENT'S COVER PICTURE – only ever the host's own pick.

  ARTWORK-PLAN. The cover is the raster picture on an event; the three ways
  one gets there are all the HOST acting: they upload one, they name a thing
  (Ask Mimi's artwork card), or they tap one in the picture picker. `set/2` is
  the one door all three go through.

  THE PLATFORM NEVER PICKS ONE (owner, Sep 27 2026). There used to be a
  fourth way – the host did nothing and a background job searched a stock
  photo on their behalf and made it the cover. "If they wanted a photo they'd
  pick one. There's no reason for it to be the cover when they had no say in
  it." It is gone: an event opens on its generated artwork until the host
  chooses a picture.

  What stays from that path is the VOCABULARY (`terms/1`): the words in what
  the host wrote that are pictures of something ("taco", "book club"). The
  picture picker offers them as its first search chips, so a host who opens it
  starts one tap from their own event.
  """


  # How many terms a query carries. Past three, a provider's relevance falls
  # off a cliff and the result stops being about the event at all.
  @max_terms 3

  # WHAT THE PLATFORM RECOGNIZES.
  #
  # Occasions and the things that picture them. Every entry has to pass one
  # test: would an image search for this word, with no other context, come back
  # with something that belongs on this event's invite? "Birthday" passes.
  # "Meeting" does not, and is deliberately absent.
  #
  # Multi-word entries match when every word is present, so "book club" fires
  # on "our book club" and on "the club we read books at" and not on "club".
  @nouns ~w(
    birthday party celebration anniversary graduation wedding engagement
    housewarming reunion farewell retirement baptism christening
    dinner lunch brunch breakfast supper feast potluck barbecue bbq picnic
    cookout tasting cocktails drinks wine beer coffee tea dessert cake pizza
    beach pool lake river ocean coast island sunset sunrise camping campfire
    hike hiking mountain forest cabin ski snowboard surf sailing boat
    concert festival gig karaoke club dancing rave opera theatre theater
    cinema movie film gallery museum
    game games bowling golf tennis football soccer basketball baseball
    hockey cricket rugby running run marathon cycling yoga gym climbing
    trail 5k 10k
    poker chess trivia quiz arcade
    halloween christmas thanksgiving hanukkah diwali eid easter carnival
    newyear
    baby shower housework garden flowers spring summer autumn winter
    roadtrip trip holiday vacation weekend retreat conference
    workshop hackathon launch opening market fair
    book knitting craft painting pottery photography
    taco burrito nachos sushi ramen noodles dumplings curry pasta paella tapas
    burger steak grill seafood oysters crawfish lobster crab cheese fondue
    chocolate cookies pancakes waffles donuts cupcakes pie baking
    cocktail margarita sangria champagne whiskey cider mimosa boba
  ) ++
    [
      "book club",
      "baby shower",
      "road trip",
      "new year",
      "board games",
      "game night",
      "movie night",
      "dinner party",
      "happy hour",
      "wine tasting",
      "secret santa",
      "bar crawl",
      "run club",
      # Walk, Journey 35: a "10K" race's picker opened on "festival".
      "trail race",
      "fun run",
      "study group",
      "pub quiz",
      "dim sum",
      "hot pot",
      "ice cream",
      "bake sale",
      "fish fry"
    ]

  @doc """
  The recognized terms in what the host wrote, in the order they appear, title
  first.

  TITLE FIRST because it is what intake distilled; the prompt is everything the
  host typed, noise included. Deduplicated, so a word in both counts once and
  counts as a title term.
  """
  def terms(build) when is_map(build) do
    title = text_of(build, :title)
    prompt = text_of(build, :prompt)

    (found_in(title) ++ found_in(prompt))
    |> Enum.uniq()
    |> Enum.take(@max_terms)
  end

  def terms(_), do: []

  @doc "The vocabulary, so a test reads the same table the gate does."
  def nouns, do: @nouns

  @doc "The most terms a query will ever carry."
  def max_terms, do: @max_terms


  @doc """
  Put a picture on the event, or take it off — through either door.

      %{"url" => "..."}                  a file the host just uploaded
      %{"query" => "...", "kind" => "..."} a thing they NAMED, resolved here
      %{"pick" => "..."}                 a result they tapped in the picture
                                         picker (CREATE-PLAN §16) – a token
                                         `PicturePicker` signed for THIS event

  EVENT-IMAGE-PLAN §4. This lives here rather than in a channel because both
  callers – the build channel and the user channel – want the same thing
  done, and none of what it does is a channel concern: it reads `Uploads`,
  asks a provider, and writes the `Build` changeset.

  The url door only accepts one of OUR OWN uploads. The card renderer fetches
  whatever is stored and embeds it, so an arbitrary host-supplied address
  would be the server fetching a URL a user chose — the resolver door exists
  precisely so naming a thing does not require that.

  `%{"url" => ""}` takes the picture off.
  """
  def set(build, params) when is_map(params) do
    with {:ok, attrs} <- attrs(build, params),
         {:ok, updated} <-
           build
           |> Autogenesis.Sandbox.Build.motif_changeset(attrs)
           |> Autogenesis.Repo.update() do
      # A new picture's point is found in the background (Sep 27 2026).
      Autogenesis.CoverFocus.ensure(updated)
      release_replaced(build, updated)
      Autogenesis.ShareArt.warm_later(updated.id)
      {:ok, updated}
    end
  end

  def set(_, _), do: {:error, "No image given."}

  # How long a replaced upload is kept before the reclaimer may look at it: a
  # day, so an email or a preview drawn from it just now still has it.
  @replaced_grace 86_400

  @doc """
  MEDIA-AUDIT S5 – the file of a cover the host has just replaced or cleared.

  Only files somebody TOOK DOWN were ever cleaned up, so every change of mind
  left the old upload in storage for good. When the picture on `was` was
  one of our uploads and `now` no longer wears it, it is scheduled for the
  same careful removal a takedown uses – still served (`blocks_serving:
  false`), and deleted by `Workers.UploadReclaimer` only once
  `Uploads.reference/1` finds nothing else using it (a saved look, a page, a
  message, another event's cover). A stock photo is not ours and is left alone.
  """
  def release_replaced(was, now) do
    old = Map.get(was || %{}, :cover_image)
    new = Map.get(now || %{}, :cover_image)

    if is_binary(old) and old != "" and old != new and Autogenesis.Uploads.our_url?(old) do
      Autogenesis.Uploads.mark_removed([old],
        reason: "cover_replaced",
        blocks_serving: false,
        grace: @replaced_grace
      )
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  What `set/2` would write, without writing it – so the owner's edit mode
  can stage it in the draft instead (WALK-LOG journey 7: the picture waits
  for Save like the rest of the Look sheet).
  """
  def attrs(build, params) when is_map(params) do
    case cover_url(params, build) do
      # Setting a picture IS choosing to show it — asking a second time
      # ("now switch the look to Photo") would be the product making a host
      # say the same thing twice. Clearing does not touch the variant,
      # because `photo` with no picture already falls back on its own and
      # putting one back should restore the choice.
      {:ok, ""} -> {:ok, %{cover_image: "", cover_credit: nil, cover_ratio: nil}}
      # THE PHOTO'S OWN SHAPE (owner, Sep 28 2026) rides with the picture, so
      # an event whose host has not chosen a shape draws it close to whole.
      {:ok, url} -> {:ok, %{cover_image: url, motif_variant: "photo", cover_credit: nil, cover_ratio: Autogenesis.CoverShape.ratio(url)}}
      {:ok, url, credit} -> {:ok, %{cover_image: url, motif_variant: "photo", cover_credit: credit, cover_ratio: Autogenesis.CoverShape.ratio(url)}}
      {:error, message} -> {:error, message}
    end
  end

  def attrs(_, _), do: {:error, "No image given."}

  @doc """
  A stock photo at the size a wide screen needs (owner's screenshots, Sep 27
  2026: a cover looked soft). Pexels' "large" is 940px, which a desktop banner
  or opening screen stretches to twice that; the same picture at `dpr=2` is
  Pexels' own "large2x", about 1,880px. Every other address comes back as it
  was.
  """
  def sharp(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{host: "images.pexels.com", query: q} = uri when is_binary(q) ->
        params = URI.decode_query(q)
        if Map.has_key?(params, "dpr"), do: url, else: URI.to_string(%{uri | query: URI.encode_query(Map.put(params, "dpr", "2"))})

      _ ->
        url
    end
  rescue
    _ -> url
  end

  def sharp(url), do: url

  @doc """
  Which provider owes an attribution mark for this cover, if any.

  GIPHY's terms require the mark wherever their content is shown, and the mark
  is a CONDITION of using the free tier — not a courtesy. So the rule lives
  here, beside the code that puts giphy content on events, rather than in each
  surface that draws one.

  Takes the stored URL, because that is where the provenance is: every surface
  downstream of `ShareCard.Assets` sees a `data:` URI with the host stripped
  off, and a host check made there would silently never fire.

  Photograph providers are absent deliberately. Unsplash asks for a credit to
  the PHOTOGRAPHER, which is a different thing in a different place (a name,
  attached to the picture) and does not belong in a platform mark.
  """
  def attribution(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{host: host} when is_binary(host) ->
        host = String.downcase(host)

        if host == "giphy.com" or String.ends_with?(host, ".giphy.com"),
          do: :giphy,
          else: nil

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  def attribution(_), do: nil

  @doc """
  The provider's mark as SVG, for a surface that is drawing their picture.

  Here rather than in each renderer for the reason the rule above is here: the
  mark is a CONDITION of the free tier, and a condition that lives in two files
  is one that gets half-updated. The card and the poster differ only in where
  it goes and how big it is, so they pass that in.

  Options:

    * `:right` — the x the pill's right edge lands on (required)
    * `:y` — the pill's top edge (required)
    * `:font` — text size; everything else scales off it
    * `:family` — the surface's own display face

  Draw it LATE in the stack. It sits over a picture nobody chose the contrast
  of, so it brings its own lozenge — the one surface the platform did choose.
  """
  def mark_svg(provider, opts \\ [])

  def mark_svg(:giphy, opts) do
    right = Keyword.fetch!(opts, :right)
    y = Keyword.fetch!(opts, :y)
    font = Keyword.get(opts, :font, 17)
    family = Keyword.get(opts, :family, "Montserrat")

    text = "POWERED BY GIPHY"
    track = font * 0.06
    pad_x = round(font * 0.95)
    pad_y = round(font * 0.6)

    # 0.80, not the 0.62 the titles are wrapped with. That number's failure
    # mode there is a line that wraps one word early — invisible. Here it sizes
    # a pill AROUND the words, so under-estimating spills white text off the
    # lozenge onto a photograph. 0.80 is the measured worst case for a heavy
    # sans (`Motif.Display`'s @advance, arrived at the same way: by measuring,
    # after guessing 0.62 and watching it overflow).
    tw = String.length(text) * 0.80 * font + track * (String.length(text) - 1)
    w = tw + pad_x * 2
    h = font + pad_y * 2
    x = right - w

    ~s|<g><rect x="#{round(x)}" y="#{round(y)}" width="#{round(w)}" height="#{round(h)}" | <>
      ~s|rx="#{round(h / 2)}" fill="#000000" fill-opacity="0.42"/>| <>
      ~s|<text x="#{round(x + w / 2)}" y="#{round(y + pad_y + font * 0.78)}" | <>
      ~s|text-anchor="middle" font-family="#{family}" font-weight="800" | <>
      ~s|font-size="#{font}" letter-spacing="#{Float.round(track, 2)}" | <>
      ~s|fill="#ffffff">#{text}</text></g>|
  end

  def mark_svg(_, _), do: ""

  # ── the two doors ─────────────────────────────────────────

  # A picker result. The token names the URL, and only this server could have
  # signed it, for this event — so storing it is storing a URL the platform
  # chose, the same standing as a resolved query.
  defp cover_url(%{"pick" => token}, build) when is_binary(token), do: resolve_pick(token, build)

  defp cover_url(%{"url" => url}, _build) when is_binary(url) do
    cond do
      String.trim(url) == "" -> {:ok, ""}
      Autogenesis.Uploads.our_url?(url) -> {:ok, String.trim(url)}
      true -> {:error, "That image cannot be used here."}
    end
  end

  defp cover_url(%{"query" => query} = params, build) when is_binary(query) do
    kind = if is_binary(params["kind"]), do: params["kind"], else: "photo"

    case Autogenesis.Providers.Images.fetch(%{"query" => query, "kind" => kind}) do
      {:ok, %{"url" => url} = found} when is_binary(url) and url != "" ->
        stock(url, found["photographer"], build)

      _ ->
        {:error, "Nothing found for that."}
    end
  rescue
    _ -> {:error, "Could not look that up."}
  end

  defp cover_url(_, _build), do: {:error, "No image given."}

  @doc """
  A picker result, turned into the address to store: `{:ok, url}` or
  `{:ok, url, credit}` for a stock photo Mimi now keeps its own copy of, or
  `{:error, message}`. The cover door and the page's Background photo
  (MEDIA-AUDIT U2) both come through here, so a stock photo is kept and
  credited the same way wherever it lands.
  """
  def resolve_pick(token, build) when is_binary(token) do
    case Autogenesis.PicturePicker.pick_details(token, Map.get(build, :id)) do
      {:ok, %{"url" => url} = pick} -> stock(url, pick["credit"], build)
      :error -> {:error, "That picture has expired – search again."}
    end
  end

  def resolve_pick(_, _), do: {:error, "No image given."}

  # A STOCK PHOTO BECOMES OURS (MEDIA-AUDIT S3, U6, Sep 28 2026). A Pexels
  # photo is copied into the owner's uploads, so the event never depends on
  # Pexels keeping it, and its photographer is kept to be named on the banner.
  # If the copy fails the pick still lands on Pexels' address – the host's
  # choice is never lost to a bad minute. Anything else (a GIF, whose terms
  # want it served by GIPHY with their mark, or a named album or film) is
  # stored as it came.
  defp stock(url, credit, build) do
    if pexels?(url) do
      stored =
        case Autogenesis.Uploads.adopt_remote_image(url, Map.get(build, :owner_id)) do
          {:ok, ours} ->
            Autogenesis.Funnel.track("cover_stock_kept", %{build_id: Map.get(build, :id), props: %{"kept" => true}})
            ours

          :error ->
            Autogenesis.Funnel.track("cover_stock_kept", %{build_id: Map.get(build, :id), props: %{"kept" => false}})
            url
        end

      name = if is_binary(credit), do: credit |> String.trim() |> String.slice(0, 60), else: ""
      {:ok, stored, if(name == "", do: nil, else: %{"name" => name, "provider" => "pexels"})}
    else
      {:ok, url}
    end
  end

  defp pexels?(url) do
    match?(%URI{host: "images.pexels.com"}, URI.parse(url))
  rescue
    _ -> false
  end

  # ── the gate ──────────────────────────────────────────────────────────────

  # Ordered by where the term APPEARS, not by where it sits in the table: a
  # query reading "pool party lake" is about the event, and one reading
  # "lake party pool" is about the table's alphabet.
  # WORDS THAT ARE NOT A PICTURE ON THEIR OWN (WALK-LOG journey 7). A movie
  # marathon is not a road race; a book club is not a nightclub. Inside a
  # phrase the table knows ("run club", "game night") they still count – the
  # phrase says which one – but alone they are the ambiguous case, and there
  # the generated artwork beats a stock photo of the wrong thing.
  @ambiguous ~w(marathon run running club game games launch opening market fair)

  defp found_in(text) when is_binary(text) do
    words = words_of(text)

    @nouns
    |> Enum.filter(&hit?(&1, words))
    |> absorb()
    |> Enum.reject(&(&1 in @ambiguous))
    |> Enum.sort_by(&position(&1, words))
  end

  defp found_in(_), do: []

  # A MULTI-WORD TERM SWALLOWS ITS OWN COMPONENTS. Fourteen single words in the
  # table also appear inside a phrase in it, so without this "Road trip to the
  # mountain" queries "road trip trip mountain" and "our book club" queries
  # "book club book club" — both strictly worse than the phrase alone, because
  # the repeated word tells a provider the event is doubly about "trip".
  defp absorb(found) do
    swallowed =
      found
      |> Enum.filter(&String.contains?(&1, " "))
      |> Enum.flat_map(&String.split(&1, " ", trim: true))
      |> Enum.flat_map(&forms/1)
      |> MapSet.new()

    # By FORM, since a word matches in either number: "game night" swallows
    # "games" as surely as it would "game".
    Enum.reject(found, fn noun ->
      not String.contains?(noun, " ") and Enum.any?(forms(noun), &MapSet.member?(swallowed, &1))
    end)
  end

  defp hit?(noun, words) do
    noun
    |> String.split(" ", trim: true)
    |> Enum.all?(fn part -> Enum.any?(forms(part), &Map.has_key?(words, &1)) end)
  end

  # ONE WORD, EITHER NUMBER. "Taco night" and "tacos", "a drink" and "drinks",
  # "cookies" and "cookie", "parties" and "party" are the same picture, and the
  # table holds one spelling of each. Both sides go through here – the host's
  # words when they are indexed, the table's when they are looked up – so a
  # match is any spelling the two share. Words of three letters or fewer are
  # left whole ("bus" is not a plural of "bu").
  @doc false
  def forms(word) when byte_size(word) <= 3, do: [word]

  def forms(word) do
    [
      word,
      String.ends_with?(word, "s") and not String.ends_with?(word, "ss") && String.slice(word, 0..-2//1),
      String.ends_with?(word, "es") && String.slice(word, 0..-3//1),
      String.ends_with?(word, "ies") && String.slice(word, 0..-4//1) <> "y"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  # A multi-word term takes the position of its FIRST word, so "road trip"
  # orders where the phrase starts.
  defp position(noun, words) do
    noun
    |> String.split(" ", trim: true)
    |> Enum.map(fn part -> part |> forms() |> Enum.map(&Map.get(words, &1, 999)) |> Enum.min() end)
    |> Enum.min(fn -> 999 end)
  end

  # word => first index. A map rather than a list because every noun in the
  # table is tested against it.
  defp words_of(text) do
    text
    |> String.downcase()
    |> String.split(~r/[^a-z0-9]+/u, trim: true)
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {word, i}, acc ->
      Enum.reduce(forms(word), acc, &Map.put_new(&2, &1, i))
    end)
  end

  defp text_of(build, key) do
    case Map.get(build, key) || Map.get(build, Atom.to_string(key)) do
      text when is_binary(text) -> text
      _ -> ""
    end
  end
end
