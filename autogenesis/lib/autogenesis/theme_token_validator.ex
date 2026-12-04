defmodule Autogenesis.ThemeTokenValidator do
  @moduledoc """
  THEME tokens, Card variants, and icon names against the renderer's known
  vocabularies. A bad token here renders SILENTLY WRONG (the Dart `_parse*`
  switches fall back to a default; an unknown icon renders a blank dot) — visibly
  off, no signal.

  These are almost all MECHANICALLY repairable, so the primary entry point is
  `repair/1` (run inside `AstRepair.repair_all`, before validation): it coerces a
  near-miss to the right token via a synonym map (serif→editorial, sharp→soft,
  flat→surface, cool→slate), falls back to the render default for anything else,
  and DROPS an unknown icon (no misleading dot). That means zero fix_code
  roundtrips for this whole class — roundtrips cost latency + money, so we spend
  them only on what genuinely needs the model's intent. `validate/1` remains as a
  cheap belt-and-suspenders net: after repair it should always pass, but if a
  repair gap ever ships an invalid token it routes to fix_code rather than out.

  Keep these sets in sync with:
    - fonts/surface/radius/style/mode/density → design_tokens.dart `_parse*`
    - card variants                           → variants.dart `cardDecoration`
    - icons                                   → ast_renderer.dart `_iconData`
  """

  @fonts ~w(editorial refined technical humanist bold elegant playful classic mono geometric)

  # THE FONT KEY IS OPEN; EVERY OTHER TOKEN IS CLOSED (owner, Sep 20 2026).
  #
  # The ten above are PAIRINGS — a display face and a body face chosen to go
  # together — and they stay, because a pairing is a thing a single family name
  # cannot express. But they were also a CEILING: `coerce/5` rewrote anything
  # else to "geometric", so a host who wanted Pacifico got a neutral sans and no
  # explanation.
  #
  # That ceiling was ours alone. The renderer has always been able to draw any
  # family (`design_tokens.dart` `customFont` → `_googleize` → the full Google
  # Fonts catalogue, bundled on purpose), and the platform already fetches
  # arbitrary families server-side for share cards — the default SIGNATURE face
  # is "Dancing Script", which this validator would have refused. One product,
  # two opposite policies, and the strict one was the one facing the host.
  #
  # So an unrecognised value that LOOKS like a family name now passes through
  # for the renderer to resolve. A value that does not is still a typo, and
  # still lands on the default.
  @open_tokens ~w(font)

  # Google Fonts family names: letters, digits, spaces, hyphens, apostrophes,
  # starting with a letter. Deliberately strict — this string is rendered into
  # an SVG server-side and handed to a font loader on the device, so nothing
  # with a bracket, a quote or a control character has any business in it.
  @family_re ~r/^[A-Za-z][A-Za-z0-9'\- ]{1,49}$/

  @surfaces ~w(paper warm ink slate)
  # "sharp" is a real renderer token (design_tokens.dart RadiusScale.sharp);
  # excluding it here silently flattened every sharp-cornered look to soft.
  @radii ~w(sharp rounded pill soft)
  @styles ~w(soft brutalist minimal premium terminal clean)
  @modes ~w(light dark auto)
  @densities ~w(compact comfortable spacious)

  @theme_specs [
    {"font", @fonts, %{
       # → geometric (modern neutral sans: Sora / Inter)
       "sans" => "geometric", "sans-serif" => "geometric", "sans serif" => "geometric",
       "grotesk" => "geometric", "grotesque" => "geometric", "modern" => "geometric",
       "neutral" => "geometric", "clean" => "geometric", "minimal" => "geometric",
       "minimalist" => "geometric", "sora" => "geometric", "inter" => "geometric",
       "montserrat" => "geometric", "poppins" => "geometric", "roboto" => "geometric",
       "helvetica" => "geometric", "arial" => "geometric", "futura" => "geometric",
       # → technical (Space Grotesk)
       "techno" => "technical", "tech" => "technical", "space grotesk" => "technical",
       "spacegrotesk" => "technical", "developer" => "technical", "data" => "technical",
       "engineering" => "technical", "scientific" => "technical",
       # → editorial (Fraunces / IBM Plex)
       "serif" => "editorial", "slab" => "editorial", "times" => "classic",
       "times new roman" => "editorial", "fraunces" => "editorial", "ibm plex" => "editorial",
       "ibm plex sans" => "editorial", "ibmplex" => "editorial", "plex" => "editorial",
       "magazine" => "editorial", "news" => "editorial", "journal" => "editorial",
       # → refined (Cormorant)
       "cormorant" => "refined", "fashion" => "refined", "couture" => "refined",
       "high-end" => "refined", "boutique" => "refined",
       # → humanist (Nunito)
       "nunito" => "humanist", "friendly" => "humanist", "soft" => "humanist",
       "approachable" => "humanist", "warm" => "humanist",
       # → bold (Anton / Oswald)
       "display" => "bold", "heavy" => "bold", "strong" => "bold", "anton" => "bold",
       "impact" => "bold", "oswald" => "bold", "bebas" => "bold", "bebas neue" => "bold",
       "condensed" => "bold", "poster" => "bold", "loud" => "bold", "headline" => "bold",
       # → elegant (Playfair Display)
       "fancy" => "elegant", "luxury" => "elegant", "luxe" => "elegant",
       "playfair" => "elegant", "playfair display" => "elegant",
       "playfairdisplay" => "elegant", "wedding" => "elegant",
       "sophisticated" => "elegant", "didot" => "elegant", "bodoni" => "elegant",
       # → playful (Fredoka)
       "rounded" => "playful", "fun" => "playful", "bubbly" => "playful",
       "handwritten" => "playful", "script" => "playful", "comic" => "playful",
       "fredoka" => "playful", "kids" => "playful", "kid" => "playful",
       "child" => "playful", "children" => "playful", "cute" => "playful",
       "whimsical" => "playful", "quicksand" => "playful",
       # → classic (Libre Baskerville / Lato)
       "traditional" => "classic", "libre baskerville" => "classic",
       "baskerville" => "classic", "lato" => "classic", "book" => "classic",
       "timeless" => "classic", "georgia" => "classic",
       # → mono (JetBrains Mono)
       "monospace" => "mono", "code" => "mono", "jetbrains" => "mono",
       "jetbrains mono" => "mono", "jetbrainsmono" => "mono", "coding" => "mono",
       "terminal" => "mono", "console" => "mono", "courier" => "mono",
       "typewriter" => "mono", "fira code" => "mono", "source code" => "mono"
     }, "geometric"},
    {"surface", @surfaces, %{
       "cool" => "slate", "cold" => "slate", "gray" => "slate", "grey" => "slate",
       "neutral" => "slate", "default" => "slate",
       "cream" => "warm", "sand" => "warm", "beige" => "warm",
       "white" => "paper", "light" => "paper", "clean" => "paper",
       "dark" => "ink", "black" => "ink", "night" => "ink"
     }, "slate"},
    {"radius", @radii, %{
       "square" => "sharp", "none" => "sharp", "angular" => "sharp", "edgy" => "sharp",
       "subtle" => "soft",
       "round" => "rounded", "curved" => "rounded",
       "full" => "pill", "circle" => "pill", "capsule" => "pill"
     }, "soft"},
    {"style", @styles, %{
       "flat" => "minimal", "plain" => "minimal", "simple" => "minimal", "basic" => "minimal",
       "luxe" => "premium", "luxury" => "premium", "elegant" => "premium",
       "polished" => "premium", "glossy" => "premium", "glass" => "premium",
       "brutal" => "brutalist", "raw" => "brutalist",
       "retro" => "terminal", "mono" => "terminal", "hacker" => "terminal",
       "modern" => "clean", "default" => "clean"
     }, "clean"},
    {"mode", @modes, %{"day" => "light", "night" => "dark", "system" => "auto"}, "auto"},
    {"density", @densities, %{
       "dense" => "compact", "tight" => "compact",
       "normal" => "comfortable", "cozy" => "comfortable",
       "airy" => "spacious", "loose" => "spacious", "relaxed" => "spacious"
     }, "comfortable"}
  ]

  @card_variants MapSet.new(
                   ~w(elevated outlined ghost inset accent gradient tile bordered glass surface)
                 )

  @card_syn %{
    "flat" => "surface", "plain" => "surface", "basic" => "surface", "card" => "surface",
    "default" => "surface", "none" => "surface",
    "raised" => "elevated", "shadow" => "elevated", "floating" => "elevated",
    "border" => "outlined", "line" => "outlined",
    "transparent" => "ghost", "clear" => "ghost",
    "sunken" => "inset", "frosted" => "glass", "blur" => "glass"
  }

  # DERIVED, not duplicated. This was a second hand-maintained copy of
  # ComponentReference's icon list, and the two drifted apart in both
  # directions: a dozen names the prompt advertised (inventory, stock, box,
  # package, supplies, store, shop, market, recent, past …) were missing here,
  # so repair_icon/1 — whose contract is "anything not known is dropped" —
  # DELETED icons the model had been explicitly told to use and the renderer
  # was perfectly able to paint. A prompt-legal icon silently became a blank
  # dot, and no validator could report it because repair ran first.
  #
  # One list now. ComponentReference.@icon_names mirrors the renderer's
  # _iconData; this set is its MapSet. @icon_syn below stays the misfire map —
  # that is a genuinely different concern (what models emit BY MISTAKE), and it
  # is allowed to name targets in this set.
  @icons MapSet.new(Autogenesis.ComponentReference.icon_names())

  @doc "The icon names repair treats as known (the derived mirror of ComponentReference)."
  def icon_set, do: @icons

  @doc """
  A per-text `font` value, tidied — or nil when it is not one.

  Takes a Google Fonts family ("Dancing Script") or one of the ten pairing
  tokens, which the renderer resolves to that pairing's display or body face
  depending on what it is drawing.

  ONE TEST FOR BOTH DOORS. The host picking a font in edit mode
  (`Draft.apply_node_op` "set_style") and the model writing one while
  generating are the same prop on the same node, so they are admitted by the
  same function — two spellings of "is this a font?" would eventually disagree,
  and the one that disagreed would be whichever door was touched last.

  A REAL FONT, NOT A FONT-SHAPED STRING (LLM-CALLS-PLAN E, Sep 26 2026). This
  admitted anything that looked like a name, so "Hogwarts Magic" passed and
  drew in the fallback face without a word. Now it must be a font the app can
  draw (`Autogenesis.Fonts`), in the loader's own spelling, or the one it was
  nearly ("Playfair" → "Playfair Display").
  """
  def family_value(v) when is_binary(v) do
    f = tidy_family(v)

    cond do
      String.downcase(f) in @fonts -> String.downcase(f)
      not Regex.match?(@family_re, f) -> nil
      true -> Autogenesis.Fonts.closest(f)
    end
  end

  def family_value(_), do: nil

  @doc "The ten curated pairings, for a picker that wants to offer them first."
  def pairings, do: @fonts

  @doc """
  The closed theme choices, for a lane that writes a theme (`LookEdit`): its
  schema is built from these, so what the model is offered and what
  `sanitize_theme/1` keeps are one list.
  """
  def choices do
    %{"surface" => @surfaces, "radius" => @radii, "style" => @styles, "mode" => ~w(light dark), "density" => @densities}
  end

  # Common LLM icon misfires (lucide/heroicon-style names, hyphenated
  # variants, and the Material Icons vocabulary Flutter-trained models emit
  # constantly) → the known glyph. Lookups also try a downcased
  # hyphen→underscore normalization against @icons first (so "bar-chart"
  # snaps to bar_chart with no entry here). A handful of expressive Material
  # names with NO glyph equivalent map to an emoji — icon props legally take
  # emojis, and "🔥" preserves a streak's meaning where dropping would erase
  # it. Anything not here and not known is dropped by repair.
  @icon_syn %{
    "sparkle" => "star", "sparkles" => "star", "magic" => "star",
    "trash-2" => "trash", "bin" => "trash", "delete-forever" => "trash",
    "pencil-alt" => "edit", "edit-2" => "edit", "write" => "edit",
    "sliders" => "settings", "tune" => "settings", "options" => "settings", "wrench" => "settings",
    "plus-circle" => "plus", "add-circle" => "add",
    "shopping-cart" => "cart", "basket" => "cart", "shopping_bag" => "bag",
    "dollar-sign" => "dollar", "currency" => "dollar", "credit-card" => "payment",
    "calendar-days" => "calendar", "date-range" => "calendar",
    "map-pin" => "pin", "location-pin" => "location", "navigation" => "location",
    "bell-ring" => "bell",
    "arrow-right" => "arrow_forward", "arrow-left" => "arrow_back",
    "chevron-down" => "down", "chevron-up" => "up",
    "checkmark" => "check", "tick" => "check", "x-circle" => "close", "cross" => "close",
    "user-circle" => "user", "account-circle" => "account", "house" => "home",
    "bar-chart-2" => "chart", "pie-chart" => "chart", "line-chart" => "chart",
    "graph" => "chart", "stats" => "chart",
    "clipboard" => "list", "list-checks" => "list", "checklist" => "list",
    "book-open" => "book", "message-circle" => "chat", "message-square" => "message",
    "comments" => "comment", "favourite" => "favorite",
    # --- Material Icons (time / history) ---
    "history" => "clock", "access_time" => "clock", "watch_later" => "clock",
    "hourglass_empty" => "clock", "timer" => "clock", "alarm" => "clock",
    "update" => "refresh", "autorenew" => "refresh", "cached" => "refresh",
    "restart_alt" => "refresh", "sync_alt" => "sync",
    # --- Material (layout / navigation) ---
    "apps" => "grid", "grid_view" => "grid", "dashboard" => "grid",
    "space_dashboard" => "grid", "view_module" => "grid",
    "arrow_forward_ios" => "arrow_forward", "arrow_back_ios" => "arrow_back",
    "expand_more" => "down", "expand_less" => "up",
    "keyboard_arrow_down" => "down", "keyboard_arrow_up" => "up",
    "north" => "up", "south" => "down",
    "open_in_new" => "external", "launch" => "open",
    # --- Material (people) ---
    "person_outline" => "person", "person_add" => "user", "account_circle" => "account",
    "group_add" => "users", "groups" => "group", "people_alt" => "people",
    # --- Material (actions / status) ---
    "favorite_border" => "favorite", "star_border" => "star", "star_outline" => "star",
    "star_rate" => "star", "stars" => "star", "auto_awesome" => "star",
    "thumb_up" => "like", "delete_outline" => "trash", "delete_forever" => "trash",
    "edit_note" => "edit", "mode_edit" => "edit", "add_circle" => "add",
    "add_circle_outline" => "add", "remove_circle" => "minus",
    "task_alt" => "check_circle", "check_circle_outline" => "check_circle",
    "done_all" => "check", "check_box" => "check", "highlight_off" => "close",
    "info_outline" => "info", "help_outline" => "info", "help" => "info",
    "error_outline" => "warning", "warning_amber" => "warning", "report_problem" => "warning",
    "lock_outline" => "lock", "lock_open" => "lock", "shield" => "secure", "security" => "secure",
    # --- Material (commerce / money) ---
    "attach_money" => "dollar", "paid" => "dollar", "savings" => "dollar",
    "payments" => "payment", "account_balance_wallet" => "payment", "credit_card" => "payment",
    "local_offer" => "tag", "sell" => "tag", "storefront" => "bag",
    # --- Material (data / charts) ---
    "show_chart" => "chart", "insights" => "chart", "leaderboard" => "chart",
    "query_stats" => "chart", "monitoring" => "chart", "trending_flat" => "chart",
    "emoji_events" => "trophy", "workspace_premium" => "award", "military_tech" => "award",
    # --- Material (content / comms) ---
    "event" => "calendar", "event_note" => "calendar", "calendar_today" => "calendar",
    "calendar_month" => "calendar", "notifications" => "bell",
    "notifications_active" => "bell", "notifications_none" => "bell",
    "photo_camera" => "camera", "photo" => "image", "photo_library" => "image",
    "collections" => "image", "location_on" => "pin", "my_location" => "location",
    "near_me" => "location", "mail_outline" => "mail", "alternate_email" => "email",
    "call" => "phone", "phone_in_talk" => "phone",
    "chat_bubble" => "chat", "chat_bubble_outline" => "chat", "forum" => "chat",
    "question_answer" => "chat", "sms" => "message", "textsms" => "message",
    "menu_book" => "book", "auto_stories" => "book", "library_books" => "book",
    "sticky_note_2" => "note", "description" => "note", "article" => "note",
    "assignment" => "list", "fact_check" => "list", "format_list_bulleted" => "list",
    "list_alt" => "list", "filter_list" => "filter", "filter_alt" => "filter",
    "play_arrow" => "play", "play_circle" => "play", "pause_circle" => "pause",
    "restaurant_menu" => "restaurant", "lunch_dining" => "food",
    "local_dining" => "dining", "fastfood" => "food",
    # --- Expressive Material names with no glyph: emoji preserves meaning ---
    "local_fire_department" => "🔥", "whatshot" => "🔥", "flame" => "🔥", "fire" => "🔥",
    "fitness_center" => "💪", "exercise" => "💪", "dumbbell" => "💪",
    "directions_run" => "🏃", "sports_score" => "🏁", "celebration" => "🎉"
  }

  # DEFINED AFTER @icon_syn, deliberately. A module attribute referenced before
  # its definition inlines as nil at compile time — the note above @emoji_icons
  # records the outage that caused last time.

  @doc """
  The misfire map: what models emit BY MISTAKE → the known glyph. Exposed so
  the parity test can assert every snake_case target is a real vocabulary
  member — a synonym pointing at an unknown name "fixes" one unknown into
  another, which repair_icon/1 then drops just the same.
  """
  def icon_synonyms, do: @icon_syn

  # NOTE: defined BEFORE repair_icon/1 uses it. A module attribute referenced
  # before its definition inlines as nil at compile time — that exact slip
  # made repair_icon raise %BadMapError{term: nil} on every emoji affordance
  # icon, silently disabling this whole repair step (and every unknown icon
  # then cost a fix_code retry).

  @emoji_icons %{
    "🏠" => "home",
    "🏡" => "home",
    "📅" => "calendar",
    "🗓" => "calendar",
    "⭐" => "star",
    "🌟" => "star",
    "✨" => "star",
    "❤" => "heart",
    "💖" => "heart",
    "🧡" => "heart",
    "💙" => "heart",
    "✅" => "check_circle",
    "✔" => "check",
    "☑" => "check",
    "➕" => "plus",
    "➖" => "minus",
    "🗑" => "trash",
    "✏" => "edit",
    "📝" => "note",
    "⚙" => "settings",
    "🔧" => "settings",
    "🔍" => "search",
    "🔎" => "search",
    "🔔" => "bell",
    "⏰" => "clock",
    "⏱" => "clock",
    "🕐" => "clock",
    "⌛" => "clock",
    "💰" => "dollar",
    "💵" => "dollar",
    "💲" => "dollar",
    "🪙" => "dollar",
    "💳" => "payment",
    "🛒" => "cart",
    "🛍" => "bag",
    "🏷" => "tag",
    "📍" => "pin",
    "🗺" => "map",
    "✉" => "mail",
    "📧" => "email",
    "📩" => "mail",
    "📞" => "phone",
    "☎" => "phone",
    "📷" => "camera",
    "📸" => "camera",
    "🖼" => "image",
    "🔒" => "lock",
    "🔐" => "lock",
    "ℹ" => "info",
    "⚠" => "warning",
    "🚩" => "flag",
    "📊" => "chart",
    "📈" => "trending_up",
    "📉" => "trending_down",
    "👤" => "user",
    "🙍" => "user",
    "🧑" => "user",
    "👥" => "users",
    "🏆" => "trophy",
    "🥇" => "award",
    "🎖" => "award",
    "🏅" => "award",
    "🎁" => "gift",
    "🔗" => "link",
    "📤" => "share",
    "↗" => "external",
    "▶" => "play",
    "⏸" => "pause",
    "💬" => "chat",
    "🗨" => "message",
    "📥" => "inbox",
    "🧾" => "receipt",
    "🍽" => "restaurant",
    "🍴" => "restaurant",
    "📁" => "folder",
    "🗂" => "folder",
    "📖" => "book",
    "📚" => "book",
    "📓" => "notebook",
    "📔" => "journal",
    "🗒" => "notes",
    "📋" => "list",
    "🔄" => "refresh",
    "🔁" => "refresh",
    "⬆" => "up",
    "⬇" => "down",
    "➡" => "arrow_forward",
    "⬅" => "arrow_back",
    "❌" => "close",
    "✖" => "close",
    "🐶" => "pets",
    "🐕" => "pets",
    "🐱" => "pets",
    "🐈" => "pets",
    "🐾" => "pets",
    "🦴" => "pets",
    "💊" => "medication",
    "💉" => "vaccines",
    "💧" => "water_drop",
    "🍦" => "icecream",
    "🍨" => "dessert",

    # ---- SECOND WAVE ---------------------------------------------------
    # The map covered 101 emoji against 292 glyph names, and the gap was not
    # random: the unmapped ones were the COMMON ones (pin, fire, walk, book).
    # A partial bridge is worse than none — it converts half a stat row and
    # leaves the other half as full-color emoji, which is the single most
    # visible incoherence in the shipped corpus. Every value below is checked
    # against @icon_names by EmptyStateIconTest.
    "📌" => "pin",
    "📕" => "book",
    "📗" => "book",
    "📘" => "book",
    "📙" => "book",
    "🏃" => "run",
    "🔥" => "fire",
    "🎯" => "target",
    "🎟" => "ticket",
    "🎫" => "ticket",
    "🍲" => "food",
    "🍛" => "food",
    "🚶" => "walk",
    "📺" => "video",
    "🎥" => "video",
    "💶" => "money",
    "💷" => "money",
    "💸" => "money",
    "💪" => "fitness",
    "🏋" => "fitness",
    "🚗" => "car",
    "🚙" => "car",
    "⚖" => "scale",
    "🚚" => "vehicle",
    "📦" => "package",
    "🧑🤝🧑" => "people",
    "✈" => "plane",
    "💼" => "briefcase",
    "⚽" => "ball",
    "🏀" => "ball",
    "⏳" => "clock",
    "🕒" => "clock",
    "🛏" => "bed",
    "😴" => "sleep",
    "🌙" => "moon",
    "☀" => "sun",
    "🌞" => "sun",
    "🌧" => "cloud",
    "⛅" => "cloud",
    "🌡" => "thermometer",
    "🌱" => "plant",
    "🪴" => "plant",
    "🍃" => "leaf",
    "☕" => "coffee",
    "💦" => "water",
    "🎵" => "music",
    "🎶" => "music",
    "🎧" => "audio",
    "🎤" => "mic",
    "🎬" => "film",
    "🎞" => "film",
    "🩺" => "medication",
    "🏥" => "medication",
    "🎒" => "bag",
    "🗃" => "folder",
    "📂" => "folder",
    "📑" => "note",
    "🖊" => "edit",
    "🖋" => "edit",
    "🔑" => "key",
    "🛡" => "shield",
    "👁" => "eye",
    "🌍" => "globe",
    "🌎" => "globe",
    "🌐" => "globe",
    "❓" => "question",
    "❔" => "question",
    "⛔" => "error",
    "🚀" => "rocket",
    "👑" => "crown",
    "🏦" => "bank",
    "🏬" => "store",
    "🧳" => "travel",
    "♻" => "refresh",
    "⚡" => "bolt",
    "🔋" => "power",
    "📶" => "analytics",
    "📱" => "phone",
    "⌚" => "clock",

    # Every clock face maps to one glyph: the model picks an arbitrary hour
    # and a half-converted row is the failure this map exists to prevent.
    "🕑" => "clock",
    "🕓" => "clock",
    "🕔" => "clock",
    "🕕" => "clock",
    "🕖" => "clock",
    "🕗" => "clock",
    "🕘" => "clock",
    "🕙" => "clock",
    "🕚" => "clock",
    "🕛" => "clock",
    "🕜" => "clock",
    "🕝" => "clock",
    "🕞" => "clock",
    "🕟" => "clock",
    "🕠" => "clock",
    "🕡" => "clock",
    "🕢" => "clock",
    "🕣" => "clock",
    "🕤" => "clock",
    "🕥" => "clock",
    "🕦" => "clock",
    "🕧" => "clock"
  }

  # ==========================================================================
  # REPAIR — mechanical coercion (runs before validation; no fix_code roundtrip)
  # ==========================================================================

  def repair(ast) when is_map(ast), do: ast |> repair_theme() |> repair_node_fonts() |> repair_val()
  def repair(other), do: other

  # ── per-text fonts, and the ceiling on them ────────────────────────────────
  #
  # A `font` on a text node overrides the page's face for those words. It is
  # what makes a page feel like the host's rather than like ours, and it is
  # also the easiest prop on the platform to overuse: a model that reaches for
  # one on every Heading produces a ransom note, and each DISTINCT family is a
  # separate download and decode on every guest's device.
  #
  # Both of those problems have the same number, which is why there is one cap
  # and it counts FAMILIES rather than nodes. Thirty headings in Pacifico is
  # one fetch and reads as deliberate; three headings in three faces is three
  # fetches and reads as an accident.
  #
  # OVER THE CAP IS A REPAIR, NOT A FAILURE. The families that appear FIRST are
  # kept and the rest of the props are dropped, so those nodes fall back to the
  # page's own face — a page that looks intentional, with no roundtrip.
  #
  # AND IT IS A CAP ON THE MODEL, NOT ON THE HOST. `repair/1` runs in
  # `AstRepair.repair_all`, which is the GENERATED path; the host's own pick
  # goes through `draft_node_op` → `Draft.apply_node_op` → `put_ast` and never
  # comes through here. That is deliberate and worth keeping:
  #
  #   * the concern was a model reaching for a different face on every heading,
  #     which is a thing the model does and a host does not; and
  #   * a host who picks a third font and watches it vanish on save has been
  #     silently overruled on their own page — the exact failure this module
  #     exists to prevent, wearing the costume of a safety rail.
  #
  # So do not "complete" this by running it over the edit path. A host may have
  # as many faces as they are willing to look at.
  #
  # EVERY BLOCK THAT SHOWS TEXT takes a font since LLM-CALLS-PLAN E (Sep 26
  # 2026), not only Heading, Text and Overline – `ComponentReference.font_block?/1`
  # – so the cap counts them all.
  @max_node_families 2

  defp repair_node_fonts(ast) do
    case node_fonts(ast, []) do
      # Nothing to do, and nothing rebuilt: this runs on every repair of every
      # build, and almost no page carries one of these.
      [] ->
        ast

      seen ->
        # A NAME THAT IS NOT A FONT IS DROPPED WHATEVER THE COUNT, and a near
        # miss becomes the font it meant ("Playfair" → "Playfair Display")
        # before anything is counted – otherwise a page under the cap would
        # hand the loader a name that fetches nothing and falls back silently,
        # which is the failure this whole module exists to stop.
        keep = seen |> Enum.map(&family_value/1) |> Enum.reject(&(is_nil(&1) or &1 in @fonts)) |> Enum.uniq() |> Enum.take(@max_node_families)
        prune_fonts(ast, keep)
    end
  end

  # Every distinct non-pairing font value on a block, in document order and
  # including junk, because the presence of junk is itself a reason to walk.
  # A PAIRING TOKEN IS FREE and never collected: the renderer resolves it to a
  # face the page already loads, so it costs no fetch and no coherence.
  defp node_fonts(node, acc) when is_map(node) do
    acc =
      case {Map.get(node, "type"), Map.get(node, "font")} do
        {t, f} when is_binary(t) and is_binary(f) ->
          f = tidy_family(f)
          if not Autogenesis.ComponentReference.font_block?(t) or String.downcase(f) in @fonts or f in acc, do: acc, else: acc ++ [f]

        _ ->
          acc
      end

    node |> Map.keys() |> Enum.sort() |> Enum.reduce(acc, &node_fonts(Map.get(node, &1), &2))
  end

  defp node_fonts(list, acc) when is_list(list), do: Enum.reduce(list, acc, &node_fonts/2)
  defp node_fonts(_, acc), do: acc

  defp prune_fonts(node, keep) when is_map(node) do
    node =
      case {Map.get(node, "type"), Map.get(node, "font")} do
        {t, f} when is_binary(t) and is_binary(f) ->
          f = tidy_family(f)

          cond do
            not Autogenesis.ComponentReference.font_block?(t) -> node
            String.downcase(f) in @fonts -> node
            family_value(f) in keep -> Map.put(node, "font", family_value(f))
            true -> Map.delete(node, "font")
          end

        _ ->
          node
      end

    Map.new(node, fn {k, v} -> {k, prune_fonts(v, keep)} end)
  end

  defp prune_fonts(list, keep) when is_list(list), do: Enum.map(list, &prune_fonts(&1, keep))
  defp prune_fonts(other, _keep), do: other

  defp repair_theme(ast) do
    case Map.get(ast, "theme") do
      theme when is_map(theme) ->
        fixed =
          Enum.reduce(@theme_specs, theme, fn {key, allowed, syn, default}, acc ->
            coerce(acc, key, allowed, syn, default)
          end)
          |> page_fonts(:repair)
          |> background_levels()

        Map.put(ast, "theme", fixed)

      _ ->
        ast
    end
  end

  defp coerce(theme, key, allowed, syn, default) do
    case Map.get(theme, key) do
      v when is_binary(v) ->
        # Normalize first (trim + downcase + collapse spaces) so a capitalized
        # or multi-word value — "Montserrat", "Space Grotesk", "Dark" — snaps to
        # the right token instead of silently hitting the default. Synonym keys
        # and the token set are all lowercase single/space-collapsed forms.
        n = v |> String.trim() |> String.downcase() |> collapse_spaces()

        cond do
          n in allowed ->
            if n == v, do: theme, else: Map.put(theme, key, n)

          # THE SYNONYMS STILL WIN OVER THE PASS-THROUGH, and that is the point
          # of keeping them. Several are real Google families — "fraunces",
          # "playfair display", "lato" — and at the THEME level the curated
          # PAIRING is the better page: Fraunces headings over an IBM Plex body
          # reads as designed, Fraunces set on everything reads as a document.
          # The synonym is "you asked for Fraunces; here is Fraunces done well".
          #
          # Others in there are not on Google Fonts at all (Helvetica, Futura,
          # Georgia, Didot), so passing them through would fetch nothing and
          # silently fall back to the platform face. Mapping them to the nearest
          # pairing is the only answer that draws anything.
          #
          # An EXACT family on one piece of text is a different question with a
          # different answer — that is the node-level `font` prop, which has no
          # synonyms because there is no pairing to choose.
          Map.has_key?(syn, n) ->
            Map.put(theme, key, Map.fetch!(syn, n))

          # Anything uncurated that IS a family — Pacifico, Lobster, Caveat —
          # is the host reaching for something we never picked for them, in
          # the loader's own spelling (it is case-sensitive). A name that is
          # not a real font takes the default like any other typo (E, Sep 26
          # 2026: it used to pass on its shape and draw in the fallback).
          key in @open_tokens and is_binary(family_value(v)) and family_value(v) not in @fonts ->
            Map.put(theme, key, family_value(v))

          true ->
            Map.put(theme, key, default)
        end

      _ ->
        theme
    end
  end

  defp collapse_spaces(s), do: String.replace(s, ~r/\s+/, " ")

  # THE PAGE'S TWO FONTS (LLM-CALLS-PLAN E, owner Sep 26 2026):
  # `heading_font` – headings, titles, big numbers' neighbours – and
  # `body_font` – everything else. Each overrides its half of `font` (a
  # pairing, or one family for both), so a page can keep its pairing's body
  # and take a themed face for its headings, which one `font` could not say.
  #
  # A value must be a real font (or a pairing token, whose display or body
  # face the renderer takes). Anything else is dropped – the page falls back
  # to `font` – and so is "": a look or the FONT row clearing them writes "",
  # and the tree keeps no empty key. On the host's door (`:sanitize`) "" is
  # KEPT, so a partial theme can clear a font that is set.
  @page_fonts ~w(heading_font body_font)

  @doc "The theme keys that set the page's heading and body faces."
  def page_font_keys, do: @page_fonts

  defp page_fonts(theme, mode) do
    Enum.reduce(@page_fonts, theme, fn key, acc ->
      case Map.get(acc, key) do
        nil -> acc
        "" when mode == :sanitize -> acc
        v -> if f = family_value(v), do: Map.put(acc, key, f), else: Map.delete(acc, key)
      end
    end)
  end

  # A family name, tidied but NOT downcased — "  dancing   script " becomes
  # "dancing script", which fetches nothing, so only whitespace is touched.
  defp tidy_family(v), do: v |> String.trim() |> collapse_spaces()

  # MEDIA-AUDIT U5 – the effects a host can pick (design_tokens.dart
  # `DesignTokens.effects`). Unset follows the drawing.
  @effects ~w(artwork confetti snow hearts emoji none)

  @doc false
  def effects, do: @effects

  @doc """
  Coerce an arbitrary (user-supplied) theme map to the legal vocabulary:
  unknown keys dropped, token fields synonym-coerced exactly like repair/1,
  accents kept only as well-formed #RRGGBB. Powers the Edit Mode restyle
  channel — users get every knob, but only in the renderer's language.
  Partial maps stay partial (only present keys are touched), so a single
  control's change can be merged over the current theme.
  """
  def sanitize_theme(theme) when is_map(theme) do
    theme
    |> Map.take(
      # MOTION-PLAN §11 added `motion`: WHETHER this event's artwork moves. What
      # the movement IS belongs to the drawing (`Motif.parse/1`'s motion block);
      # this is the event's own switch, which is why it is a theme token and not
      # a bank field.
      # MEDIA-AUDIT U5 added `effect` and `effect_emoji`: what drifts across
      # the page, the host's own choice beside the drawing's.
      # COVER-PLAN §2–3 added the background's source and its two sliders,
      # and `mode_by` – "host" once the host chose Light or Dark themselves.
      ~w(accent accent2 mode font heading_font body_font density radius surface style background_image background_treatment motion effect effect_emoji
         background_source background_strength background_blur mode_by cover_tint cover_motion)
    )
    |> then(fn t ->
      Enum.reduce(@theme_specs, t, fn {key, allowed, syn, default}, acc ->
        if Map.has_key?(acc, key), do: coerce(acc, key, allowed, syn, default), else: acc
      end)
    end)
    |> page_fonts(:sanitize)
    |> sanitize_hex("accent")
    |> sanitize_hex("accent2")
    |> sanitize_background()
  end

  def sanitize_theme(_), do: %{}

  @doc """
  THE WHOLE-PAGE FONT RESETS THE TWO HALVES (LLM-CALLS-PLAN E). A host
  choosing a pairing on the FONT row means the whole page – and a heading or
  body font left over from before would go on overriding it without a word.
  So a sanitized PARTIAL about to be merged over a page's theme, that sets
  `font` and says nothing of a half, clears that half. Applied where a partial
  is merged (`Editing.stage_theme`, `DeclaredTheme.declare`), not in
  `sanitize_theme/1`, which only cleans.
  """
  def reset_page_fonts(clean) when is_map(clean) do
    if Map.has_key?(clean, "font"),
      do: Enum.reduce(@page_fonts, clean, &Map.put_new(&2, &1, "")),
      else: clean
  end

  # Backdrop image: http(s) URL only (empty string clears it); treatment is a
  # closed pair. Anything else is dropped rather than guessed.
  defp sanitize_background(theme) do
    theme =
      case Map.get(theme, "background_image") do
        "" -> theme
        v when is_binary(v) ->
          if String.starts_with?(String.trim(v), ["http://", "https://"]),
            do: Map.put(theme, "background_image", String.trim(v)),
            else: Map.delete(theme, "background_image")

        nil -> theme
        _ -> Map.delete(theme, "background_image")
      end

    theme =
      case Map.get(theme, "motion") do
        v when v in ["on", "off"] -> theme
        nil -> theme
        _ -> Map.delete(theme, "motion")
      end

    theme =
      case Map.get(theme, "effect") do
        v when v in @effects -> theme
        nil -> theme
        _ -> Map.delete(theme, "effect")
      end

    # One emoji – a short string, never markup; the client draws one grapheme.
    theme =
      case Map.get(theme, "effect_emoji") do
        v when is_binary(v) and byte_size(v) in 1..32 -> Map.put(theme, "effect_emoji", String.trim(v))
        nil -> theme
        _ -> Map.delete(theme, "effect_emoji")
      end

    theme = background_levels(theme)

    case Map.get(theme, "background_treatment") do
      # MOTION-PLAN §11 added "none": the treatment now governs the whole PAGE
      # GROUND (an explicit picture, the cover blurred, or art from the event's
      # palette), so a host needs a way to say "flat page". Mirrored in
      # `Autogenesis.Ground.treatments/0` and in design_tokens.dart.
      v when v in ["tint", "vivid", "none"] -> theme
      nil -> theme
      _ -> Map.delete(theme, "background_treatment")
    end
  end

  # COVER-PLAN §2–3 and §5 (`cover_tint`, a slider like the other two, and
  # `cover_motion`). The background's source is a closed set
  # (`Autogenesis.Ground.sources/0`); its strength and blur are sliders, a
  # number from 0 to 1 (clamped, two places); `mode_by` says only "host".
  # "" on the three background keys is kept: it is "back to the default", the
  # way a complete saved look clears them (`SavedLooks.complete/1`). Anything
  # else is dropped rather than guessed.
  defp background_levels(theme) do
    theme =
      case Map.get(theme, "background_source") do
        "" ->
          theme

        v when is_binary(v) ->
          if v in Autogenesis.Ground.sources(), do: theme, else: Map.delete(theme, "background_source")

        nil ->
          theme

        _ ->
          Map.delete(theme, "background_source")
      end

    theme =
      Enum.reduce(~w(background_strength background_blur cover_tint), theme, fn key, acc ->
        case Map.get(acc, key) do
          v when is_number(v) -> Map.put(acc, key, v |> max(0) |> min(1) |> Kernel.*(1.0) |> Float.round(2))
          "" -> acc
          nil -> acc
          _ -> Map.delete(acc, key)
        end
      end)

    # COVER-PLAN §5: a moving cover is on or off ("" – off, the default).
    theme =
      case Map.get(theme, "cover_motion") do
        v when v in ["on", "off", ""] -> theme
        nil -> theme
        _ -> Map.delete(theme, "cover_motion")
      end

    case Map.get(theme, "mode_by") do
      "host" -> theme
      # "" hands Light or Dark back to the cover ("Match the cover").
      "" -> theme
      nil -> theme
      _ -> Map.delete(theme, "mode_by")
    end
  end

  defp sanitize_hex(theme, key) do
    case Map.get(theme, key) do
      v when is_binary(v) ->
        v = String.trim(v)

        if Regex.match?(~r/^#[0-9A-Fa-f]{6}$/, v),
          do: Map.put(theme, key, String.upcase(v)),
          else: Map.delete(theme, key)

      _ ->
        theme
    end
  end

  # Deep-walk every node: coerce Card variants, synonym-map or drop unknown icons.
  #
  # `in_empty` tracks whether we are inside an empty-state icon slot, because
  # that slot is the one place a dropped icon is destructive (see repair_icon/2).
  # It is threaded from the PARENT rather than sniffed from the node's own shape:
  # an inline `empty` spec is a bare {icon,title,subtitle} map with no "type",
  # and so is a Timeline item — indistinguishable alone, exact by key.
  defp repair_val(node, in_empty \\ false)

  defp repair_val(node, in_empty) when is_map(node) do
    empty_here = in_empty or Map.get(node, "type") == "EmptyState"

    node
    |> repair_card_variant()
    |> repair_icon(empty_here)
    |> repair_icon_name()
    |> Map.new(fn {k, v} -> {k, repair_val(v, k == "empty")} end)
  end

  defp repair_val(list, in_empty) when is_list(list),
    do: Enum.map(list, &repair_val(&1, in_empty))

  defp repair_val(other, _in_empty), do: other

  defp repair_card_variant(%{"type" => "Card", "variant" => v} = node) when is_binary(v) do
    cond do
      MapSet.member?(@card_variants, v) -> node
      Map.has_key?(@card_syn, v) -> Map.put(node, "variant", Map.fetch!(@card_syn, v))
      true -> Map.put(node, "variant", "surface")
    end
  end

  defp repair_card_variant(node), do: node

  defp repair_icon(%{"icon" => icon} = node, in_empty) when is_binary(icon) do
    cond do
      # Unknown glyph NAME in an EMPTY-STATE slot: fall back, never drop.
      # Everywhere else an icon is decoration and dropping it costs a dot. In an
      # empty state the icon is the ONLY thing keying the 84px accent badge, so
      # `Map.delete` doesn't remove a glyph, it removes the whole designed
      # surface and leaves two lines of grey text — the loudest possible failure
      # in the one view the no-demo-data rule guarantees every user sees first.
      # EmptyStateValidator's own table is parity-tested against @icons, so this
      # fires only on a name the MODEL invented, and a plausible glyph beats a
      # vanished badge.
      glyph_name?(icon) and not MapSet.member?(@icons, icon) and in_empty ->
        Map.put(
          node,
          "icon",
          resolve_glyph(icon) || Autogenesis.EmptyStateValidator.default_glyph()
        )

      # Unknown glyph NAME: normalize/synonym-map or drop (no misleading dot).
      glyph_name?(icon) and not MapSet.member?(@icons, icon) ->
        case resolve_glyph(icon) do
          nil -> Map.delete(node, "icon")
          mapped -> Map.put(node, "icon", mapped)
        end

      # EMOJI in an AFFORDANCE icon slot (nav items, buttons, stat items, row
      # actions): swap to the real glyph — "emoji-as-icons" is the #1
      # generated-UI tell the doctrine bans, now guaranteed mechanically.
      # Expressive spots keep their emoji: empty-state icons and anything that
      # doesn't look like an affordance never match, and an UNMAPPED emoji is
      # left alone even on an affordance (a visible emoji beats a wrong glyph).
      not glyph_name?(icon) and affordance?(node) ->
        case Map.get(@emoji_icons, normalize_emoji(icon)) do
          nil -> node
          mapped -> Map.put(node, "icon", mapped)
        end

      true ->
        node
    end
  end

  defp repair_icon(node, _in_empty), do: node

  # The Icon COMPONENT's own prop is "name" (its required prop, so never
  # dropped — an unmapped unknown stays and renders the neutral dot rather
  # than cascading into a required-props error).
  defp repair_icon_name(%{"type" => "Icon", "name" => n} = node) when is_binary(n) do
    if glyph_name?(n) and not MapSet.member?(@icons, n) do
      case resolve_glyph(n) do
        nil -> node
        mapped -> Map.put(node, "name", mapped)
      end
    else
      node
    end
  end

  defp repair_icon_name(node), do: node

  # Unknown glyph → known glyph (or emoji): exact set membership after a
  # downcase + hyphen→underscore normalization ("Bar-Chart" → bar_chart),
  # then the synonym table on both the raw and normalized spellings.
  defp resolve_glyph(icon) do
    normalized = icon |> String.downcase() |> String.replace("-", "_")

    cond do
      MapSet.member?(@icons, normalized) -> normalized
      mapped = Map.get(@icon_syn, icon) -> mapped
      mapped = Map.get(@icon_syn, normalized) -> mapped
      true -> nil
    end
  end

  # A node whose "icon" is an AFFORDANCE, not decoration: it navigates
  # ("screen" — nav/sidebar items), fires an action ("action_id" — buttons,
  # fabs, menu entries, ListRow row-actions), presents a metric ("value" —
  # Stat/StatRow items), or is one of the chrome component types. Empty-state
  # specs ({"icon","title","subtitle"}, no type) deliberately don't match.
  @affordance_types MapSet.new(
                      ~w(Icon Button Fab Stat StatCard Toolbar NavBar Sidebar Menu Breadcrumbs)
                    )

  defp affordance?(node) when is_map(node) do
    is_map_key(node, "screen") or is_map_key(node, "action_id") or
      is_map_key(node, "value") or
      MapSet.member?(@affordance_types, to_string(node["type"] || ""))
  end

  defp affordance?(_), do: false

  # KEYS IN @emoji_icons MUST ALREADY BE NORMALIZED. Lookup normalizes the
  # INPUT, so a key still carrying a ZWJ, variation selector or skin tone can
  # never match anything and reads as a mapping that silently does nothing.
  #
  # Emoji normalize: strip the variation selector (U+FE0F) and ZWJ (U+200D)
  # before lookup, so "\u270F\uFE0F" and "\u270F" both match. Values are all
  # in @icons.
  defp normalize_emoji(s) do
    s
    |> String.replace("\uFE0F", "")
    |> String.replace("\u200D", "")
    |> String.replace(~r/[\x{1F3FB}-\x{1F3FF}]/u, "")
    |> String.trim()
  end


  # ==========================================================================
  # VALIDATE — cheap net (after repair this should always pass)
  # ==========================================================================

  @doc "Returns :ok or {:error, [reasons]}."
  def validate(ast) when is_map(ast) do
    errors =
      []
      |> check_theme(Map.get(ast, "theme"))
      |> walk(ast)

    case errors do
      [] -> :ok
      _ -> {:error, Enum.reverse(errors)}
    end
  end

  def validate(_), do: :ok

  defp check_theme(errors, theme) when is_map(theme) do
    Enum.reduce(@theme_specs, errors, fn {key, allowed, _syn, _default}, acc ->
      case Map.get(theme, key) do
        v when is_binary(v) ->
          cond do
            v in allowed ->
              acc

            # The open key: a family name repair passed through is legal here
            # too, or this net would bounce to fix_code every page that uses
            # one — the exact "silently wrong" failure the module exists to
            # stop, inverted into a loud wrong one.
            key in @open_tokens and Regex.match?(@family_re, v) ->
              acc

            key in @open_tokens ->
              ["theme.#{key} \"#{v}\" is neither a pairing (#{Enum.join(allowed, ", ")}) nor a font family name." | acc]

            true ->
              ["theme.#{key} \"#{v}\" is not a valid token — use one of: #{Enum.join(allowed, ", ")}." | acc]
          end

        _ ->
          acc
      end
    end)
  end

  defp check_theme(errors, _), do: errors

  defp glyph_name?(s), do: is_binary(s) and Regex.match?(~r/^[a-z][a-z0-9_\-]*$/, s)

  defp walk(errors, node) when is_map(node) do
    errors = check_icon(errors, Map.get(node, "icon"))
    errors = check_variant(errors, Map.get(node, "type"), Map.get(node, "variant"))
    node |> Map.values() |> Enum.reduce(errors, fn v, acc -> walk(acc, v) end)
  end

  defp walk(errors, list) when is_list(list) do
    Enum.reduce(list, errors, fn v, acc -> walk(acc, v) end)
  end

  defp walk(errors, _), do: errors

  defp check_icon(errors, icon) when is_binary(icon) do
    if glyph_name?(icon) and not MapSet.member?(@icons, icon) do
      ["Unknown icon name \"#{icon}\" — renders as a blank dot. Use a known glyph name or an emoji." | errors]
    else
      errors
    end
  end

  defp check_icon(errors, _), do: errors

  defp check_variant(errors, "Card", v) when is_binary(v) do
    if MapSet.member?(@card_variants, v) do
      errors
    else
      valid = @card_variants |> MapSet.to_list() |> Enum.sort() |> Enum.join(", ")
      ["Card variant \"#{v}\" is unknown — use one of: #{valid}." | errors]
    end
  end

  defp check_variant(errors, _type, _v), do: errors
end
