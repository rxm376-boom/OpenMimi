defmodule Autogenesis.ScaffoldCopy do
  @moduledoc """
  THE PLATFORM'S OWN WORDS, IN THE EVENT'S LANGUAGE (owner, Sep 20 2026).

  When a host taps "add a block", the server materializes a fragment from
  `InsertTemplates` — a canned node plus the state seeds its copy lives in.
  That copy is written here, in English, and it goes straight into the tree. On
  a Spanish event it lands as English beside Spanish, which is the one hole the
  rest of the language work does not cover.

  ## Why this is a table and not a model call

  Every other path that puts words on a page runs `CopyPass`, an LLM pass that
  writes in the event's voice AND its language. This path deliberately does
  not, for three reasons:

    * IT IS A TAP. A host adding a block expects it to appear. A model call
      turns an instant edit into a wait, on every block, forever.
    * THE STRINGS ARE FIXED. "No questions yet.", "Leave a note…" — they are
      the same on every event that ever uses that block, so translating them
      per event is paying repeatedly for one answer.
    * THERE IS NO VOICE TO PRESERVE. These are scaffolding the host is expected
      to write over. `CopyPass` earns its cost on a page's real copy; it would
      not earn it on an empty state.

  A rewrite that lands AFTER the host is looking at the block is also the exact
  failure `CopyPass` was built to avoid — "a block that lands and then re-words
  itself changes labels under somebody already reading them". A table has no
  such moment: the words are right when the block appears.

  ## What may be translated

  The deterministic half, and the half that matters. A model let loose on a
  tree will happily translate a `$state` path, an action name or a closed
  vocabulary value, and the page breaks rather than localizes. So:

    * only the props in `@display_props` — the ones a person reads;
    * never a value containing `$`, which is a binding, not a sentence;
    * never a key, a type, an action id or an enum value, because none of those
      are reachable from a display prop.

  Anything with no translation is left in English. A missing entry is a gap in
  a table, never a broken page — and `scaffold_copy_test` fails when a template
  ships a string this table has never heard of, so the gap is loud at build
  time instead of quiet on somebody's event.
  """

  # The props whose values a person READS. Everything else in a node is
  # structure. Deliberately a list and not "every string prop": a new prop that
  # carries words has to be added here on purpose, which is the same discipline
  # `@style_props` keeps.
  @display_props ~w(content title label subtitle placeholder hint empty eyebrow meta description open_label closed_label closed_message submit_label)

  # The subset of the above that a DATA-DRIVEN node uses as a field name
  # instead of as words (see `walk/2`). Deliberately not all of them: `empty`,
  # `placeholder`, `hint` and `content` are never selectors — an Agenda's
  # `empty` is what it says when it has no rows, which is copy on any node —
  # and excluding those too silently left every empty state in English.
  @selector_props ~w(title subtitle meta label description eyebrow)

  @doc "The display props this module will touch."
  def display_props, do: @display_props

  # ── the table ──────────────────────────────────────────────────────────────
  #
  # Keyed on the ENGLISH SOURCE STRING, gettext-style. That is fragile in one
  # specific way — editing the English silently orphans the translation — and
  # the test is what makes it safe: it walks every template in the palette,
  # collects what this module would try to translate, and fails on anything
  # missing. So an English copy edit breaks a test, not an event.
  #
  # HOUSE STYLE TRAVELS. En dashes stay en dashes; an ellipsis stays a single
  # character. A translation that "fixes" punctuation would make the Spanish
  # page look like a different product from the English one.
  @es %{
    "Save" => "Guardar",
    # Interactive recipes are available immediately in the event language.
    "Activity" => "Actividad",
    "Add an entry" => "Añadir un registro",
    "Add the first note below." => "Añade la primera nota abajo.",
    "Availability" => "Disponibilidad",
    "Away score" => "Puntos del equipo visitante",
    "Away team" => "Equipo visitante",
    "Category" => "Categoría",
    "Copy event name" => "Copiar el nombre del evento",
    "Details" => "Detalles",
    "Done" => "Terminado",
    "Event checklist" => "Lista de tareas del evento",
    "Event notes" => "Notas del evento",
    "Home score" => "Puntos del equipo local",
    "Home team" => "Equipo local",
    "In progress" => "En curso",
    "Item" => "Tarea",
    "Match results" => "Resultados de los partidos",
    "No activities yet" => "Aún no hay actividades",
    "No entries yet" => "Aún no hay registros",
    "No items yet" => "Aún no hay tareas",
    "No results yet" => "Aún no hay resultados",
    "No suggestions yet" => "Aún no hay sugerencias",
    "No tables yet" => "Aún no hay mesas",
    "Nobody has marked a night yet" => "Todavía nadie ha elegido una noche",
    "Note" => "Nota",
    "Results" => "Resultados",
    "Schedule notes" => "Notas del programa",
    "Share one with the group." => "Comparte una con el grupo.",
    "Suggestions" => "Sugerencias",
    "Tap the nights that work and you're first on the board." => "Marca las noches que te vienen bien para empezar.",
    "The bracket fills itself" => "El cuadro se completa automáticamente",
    "The draw" => "El cuadro del torneo",
    "The host can add an activity below." => "Quien organiza el evento puede añadir una actividad abajo.",
    "The host can add the first item below." => "Quien organiza el evento puede añadir la primera tarea abajo.",
    "The host can enter a match below." => "Quien organiza el evento puede registrar un partido abajo.",
    "The host can record an amount below." => "Quien organiza el evento puede registrar una cantidad abajo.",
    "Add tables in the event editor." => "Añade las mesas en el editor del evento.",
    "Two people going and the first round appears." => "La primera ronda aparece cuando dos personas confirman su asistencia.",
    "Upcoming" => "Próximo",
    "Your suggestion" => "Tu sugerencia",
    "Closed" => "Cerrado",
    "Open" => "Abierto",
    "The host has closed this window." => "La persona organizadora ha cerrado este plazo.",

    # Empty states — what a block says before anybody has used it.
    "No stickers yet – be the first." => "Aún no hay pegatinas – sé el primero.",
    "No notes yet – be the first." => "Aún no hay notas – sé el primero.",
    "No questions yet." => "Aún no hay preguntas.",
    "No dates yet" => "Aún no hay fechas",
    "Nothing scheduled yet" => "Aún no hay nada programado",
    "Forecast" => "Pronóstico",
    "The weather on the day" => "El tiempo del día",
    "Nothing on the timeline yet." => "Aún no hay nada en el programa.",
    "Add photos and stickers." => "Añade fotos y pegatinas.",
    "Add a few and let everyone vote." => "Añade algunas y que voten todos.",
    "The plan for the day goes here." => "Aquí va el plan del día.",

    # Prompts and placeholders — an invitation to type.
    "Paste a video link" => "Pega un enlace de vídeo",
    "Add a track" => "Añade una canción",
    "Leave a note…" => "Deja una nota…",
    "Ask anything…" => "Pregunta lo que quieras…",
    "Sign the guestbook" => "Firma el libro de visitas",
    "Questions" => "Preguntas",

    # Generic scaffolding — the words a host is meant to write over. Kept
    # equally generic in Spanish: a placeholder that reads as finished copy
    # does not get replaced.
    "Headline" => "Titular",
    "Page title" => "Título de la página",
    "Card title" => "Título de la tarjeta",
    "Section" => "Sección",
    "Section label" => "Etiqueta de sección",
    "New section" => "Nueva sección",
    "New heading" => "Nuevo título",
    "New band" => "Nueva franja",
    "Overline" => "Antetítulo",
    "Label" => "Etiqueta",
    "A short subtitle." => "Un subtítulo corto.",
    "One line of context underneath." => "Una línea de contexto debajo.",
    "Write something here." => "Escribe algo aquí.",
    "Add the card's content here." => "Añade aquí el contenido de la tarjeta.",
    "Add the details here." => "Añade aquí los detalles.",
    "Announce something here." => "Anuncia algo aquí.",
    "Group things in here." => "Agrupa cosas aquí.",
    "Something worth knowing." => "Algo que conviene saber.",
    "The answer goes here." => "Aquí va la respuesta.",
    "Add **rich text** here – lists, links, and more." =>
      "Añade **texto enriquecido** aquí – listas, enlaces y más.",
    "Left side." => "Lado izquierdo.",
    "Right side." => "Lado derecho.",

    # READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026) — the cover,
    # bring list, schedule, poll and FAQ looks. Buttons first: these are what
    # a guest taps, so they are the ones that must never land in English.
    "Add" => "Añadir",
    "Remove" => "Quitar",
    # Split costs (TOURNAMENT-AND-MONEY-RULINGS §3, Oct 3 2026).
    "Squaring up" => "Cuentas claras",
    "Who owes who" => "Quién le debe a quién",
    "Everyone going is in the split. Mark a payment done and it drops off the list for everyone." =>
      "Todos los que van entran en el reparto. Marca un pago como hecho y desaparece de la lista para todos.",
    "What was it?" => "¿Qué era?",
    "Amount" => "Importe",
    "I paid this" => "Lo pagué yo",
    "Nothing to settle yet" => "Aún no hay nada que saldar",
    "Log what you paid and everyone's balance – plus the fewest payments to clear it – shows up here." =>
      "Apunta lo que pagaste y aquí aparece el saldo de cada uno, con los menos pagos posibles para saldarlo.",
    "I'll bring it" => "Yo lo traigo",
    "Hand it back" => "Ya no lo traigo",
    "Vote" => "Votar",
    "Your pick" => "Tu elección",
    "Add something to bring" => "Añade algo para traer",
    "Add a choice" => "Añade una opción",
    "Nothing on the list yet" => "Aún no hay nada en la lista",
    "Add the first thing and guests can claim it." => "Añade lo primero y los invitados podrán apuntarse.",
    "No choices yet" => "Aún no hay opciones",
    "Add a few and everyone gets one vote." => "Añade algunas y cada uno tendrá un voto.",
    "Bring list" => "Lista para traer",
    "What to bring" => "Qué traer",
    # The menu part (Journey 17).
    "Menu" => "Menú",
    "What we're serving" => "Lo que servimos",
    "No dishes yet" => "Aún no hay platos",
    "Add the first dish and its course." => "Añade el primer plato y su tiempo.",
    "Claim something and everyone sees it's covered." => "Apúntate a algo y todos verán que está cubierto.",
    "The plan" => "El plan",
    "How it runs" => "Cómo va",
    "Times may move a little on the day." => "Los horarios pueden variar un poco ese día.",
    "Quick vote" => "Votación rápida",
    "What do you think?" => "¿Qué opinas?",
    "One vote each – tap it again to take it back." => "Un voto por persona – tócalo otra vez para retirarlo.",
    "Good to know" => "Conviene saber",
    "Questions and answers" => "Preguntas y respuestas",
    "What should I wear?" => "¿Qué me pongo?",
    "Can I bring someone?" => "¿Puedo traer a alguien?",
    "Is there parking?" => "¿Hay aparcamiento?",
    "Add the answer here." => "Añade aquí la respuesta.",
    "You're invited" => "Te invitamos",

    # Small fixed labels.
    "Heads up" => "Atención",
    "Chip in" => "Aporta",
    "Counting down to" => "Cuenta atrás para",
    "since launch" => "desde el lanzamiento",
    "Progress" => "Progreso",
    "Scan me" => "Escanéame",
    "Tap to expand" => "Toca para desplegar",

    # Ordinals, for a steps block.
    "First" => "Primero",
    "Second" => "Segundo",
    "Third" => "Tercero",

    # Field labels on a details block.
    "Where" => "Dónde",
    "When" => "Cuándo",
    "Who" => "Quién"
  }

  @tables %{"es" => @es}

  @doc "The languages this table covers. English needs no entry — it IS the key."
  def languages, do: Map.keys(@tables)

  @doc "The table for one language, for the test that keeps it honest."
  def table(lang), do: Map.get(@tables, lang, %{})

  # ── translating a fragment ─────────────────────────────────────────────────

  @doc """
  Translate the display strings in a materialized fragment — a node, a map of
  state seeds, or any nesting of them.

  English, an unknown language, a nil: the input comes back UNCHANGED and
  untouched, not rebuilt. This runs on every insert on every event, and the
  overwhelming majority are English.
  """
  def translate(value, lang)

  def translate(value, lang) when is_binary(lang) and lang != "" and lang != "en" do
    case Map.get(@tables, lang) do
      nil -> value
      table -> walk(value, table)
    end
  end

  def translate(value, _lang), do: value

  @doc """
  STATE SEEDS are a flat map of key => value, and the values ARE the copy —
  `InsertTemplates` hoists a fragment's words into fresh `_c*` keys so they are
  tap-editable. There is no prop name to check here, so the rule is different
  and simpler: translate any string that is in the table.

  That is safe for the same reason the prop list is: a seed value the table has
  never seen is left exactly as it was, and the table only ever holds sentences
  this module wrote.
  """
  def translate_seeds(seeds, lang)

  def translate_seeds(seeds, lang) when is_map(seeds) and is_binary(lang) and lang != "" and lang != "en" do
    case Map.get(@tables, lang) do
      nil ->
        seeds

      table ->
        Map.new(seeds, fn
          {k, v} when is_binary(v) -> {k, if(copy_like?(v), do: Map.get(table, v, v), else: v)}
          {k, v} -> {k, walk(v, table)}
        end)
    end
  end

  def translate_seeds(seeds, _lang), do: seeds

  @doc """
  Every string in a fragment that `translate/2` WOULD try to look up, whether
  or not the table has it. The test walks the whole palette through this and
  holds each language's table to it, so a template added without translations
  fails a test rather than shipping English into a Spanish event.
  """
  def translatable(value), do: value |> collect([]) |> Enum.uniq()

  @doc """
  The seed values that are COPY, not data.

  A fragment's seeds hold both: "Card title" beside "0", "2027-01-01" and a
  hex colour. Translating by table lookup is already safe for the data — a
  miss leaves it alone — but the COVERAGE test needs to know the difference,
  or it demands a Spanish translation of the number zero.

  One definition, used by the translation and by the test, so the two cannot
  come to disagree about what a word is.
  """
  def seed_copy(seeds) when is_map(seeds) do
    for {_k, v} <- seeds, is_binary(v), copy_like?(v), do: v
  end

  def seed_copy(_), do: []

  # ── internals ──────────────────────────────────────────────────────────────

  # A DATA-DRIVEN NODE'S "title" IS A COLUMN, NOT A SENTENCE.
  #
  # The Agenda template is the case that found this:
  #
  #     "data_source" => "$state.schedule", "date_field" => "at",
  #     "title" => "title", "subtitle" => "place",
  #     "empty" => %{"title" => "Nothing scheduled yet", …}
  #
  # `title` there means "read each row's `title` field", exactly like
  # `date_field` above it. Translated, the Agenda would look for a field called
  # "título", find nothing, and render every row blank — a schedule that is
  # silently empty on every Spanish event, which is the worst failure this
  # module could ship and the reason the guard is not just the `$` test.
  #
  # `data_source` is the marker: a node that has one addresses rows, so its own
  # display props are selectors. Its `empty` block still holds real copy, and
  # still gets translated — that map has no `data_source` of its own, so the
  # recursion answers correctly without a second rule.
  defp walk(node, table) when is_map(node) do
    selectors? = Map.has_key?(node, "data_source")

    Map.new(node, fn
      {k, v} when is_binary(v) ->
        if words?(k, selectors?) and translatable?(v),
          do: {k, Map.get(table, v, v)},
          else: {k, v}

      {k, v} ->
        {k, walk(v, table)}
    end)
  end

  defp walk(list, table) when is_list(list), do: Enum.map(list, &walk(&1, table))
  defp walk(other, _table), do: other

  # A BINDING IS NOT A SENTENCE. "$state.title" and "$item.name | truncate:60"
  # are addresses into the page's own data; translating one does not localize
  # anything, it breaks the read. The `$` test is the whole guard and it is
  # deliberately blunt — a display string that genuinely contains a dollar sign
  # is left in English, which is a far cheaper mistake than the other one.
  # Is this prop WORDS on this node? A display prop always is, unless the node
  # addresses rows and the prop is one a row can be addressed by.
  defp words?(key, selectors?) do
    key in @display_props and not (selectors? and key in @selector_props)
  end

  defp translatable?(v), do: v != "" and not String.contains?(v, "$")

  # IS THIS A WORD, OR A VALUE THAT HAPPENS TO BE A STRING? Seeds carry both —
  # "Card title" sits beside "0", "2027-01-01" and "#4F46E5" — and only the
  # first is something a person reads.
  #
  # The test is "does it contain a letter", which settles the number, the date
  # and the emoji in one rule rather than three. Two things have letters and
  # are still not prose, so they get a clause each: a URL, and a hex colour
  # (whose A-F are letters, which is how "#4F46E5" first slipped through).
  defp copy_like?(v) do
    translatable?(v) and
      String.match?(v, ~r/\p{L}/u) and
      not String.match?(v, ~r"^https?://") and
      not String.match?(v, ~r/^#[0-9A-Fa-f]{3,8}$/)
  end

  defp collect(node, acc) when is_map(node) do
    selectors? = Map.has_key?(node, "data_source")

    Enum.reduce(node, acc, fn
      {k, v}, a when is_binary(v) ->
        if words?(k, selectors?) and translatable?(v), do: [v | a], else: a

      {_k, v}, a ->
        collect(v, a)
    end)
  end

  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_other, acc), do: acc
end
