defmodule Autogenesis.TemplateExtras do
  @moduledoc """
  A GALLERY TEMPLATE'S OWN IDEAS AND MESSAGES, written once rather than on
  every copy (owner, Sep 26 2026).

  An event composed from a sentence gets two background passes: the ideas
  that fit it (`IdeasPass` – which blocks its host might add, its theme, a
  themed playlist or video) and Mimi's messages to its guests in its own
  voice (`VoicePass`). A template copy got neither – it never passes through
  generation – so its Make it yours offered no ideas and its guests got the
  platform's stock lines.

  A template's occasion and page are fixed, so the answers are too. They are
  written ONCE per template, by answering each pass's own request
  (`IdeasPass.request/1`, `VoicePass.request/2`, both over `event/1` – the
  event as a copy starts), and kept in the template's file under two envelope
  keys:

    * `"mimi_ideas"` – `%{"cards", "theme", "media"}`, `IdeasPass`'s shape;
    * `"mimi_voice"` – `%{id => line}`, `VoicePass`'s shape.

  `carry/2` puts them on the copy with NO model call. Both go through the
  passes' own keepers on the way in (`IdeasPass.normalize/1`,
  `VoicePass.keep/1`), so a template whose idea has since left the catalog,
  or whose line lost a fill-in, carries only what is still safe – the rest
  falls back to the ranking and the platform's lines, as a failed pass does.
  `problems/1` is what the guard test holds every template to.

  NOT THE SHELLS: a shell's event is composed from the host's own sentence
  and gets both passes live, written for THAT event. THE RECORD ("Add past
  event") carries ideas for its Memories page and no messages – a night
  that already happened is sent no countdown and no asks (owner, Sep 27
  2026).
  """

  alias Autogenesis.{IdeasPass, Templates, VoicePass}

  @ideas_key "mimi_ideas"
  @voice_key "mimi_voice"

  def ideas_key, do: @ideas_key
  def voice_key, do: @voice_key

  @doc "Does this template get its own ideas?"
  def wanted?(%{"slug" => slug}), do: slug == Templates.record_slug() or not Templates.server_owned_slug?(slug)
  def wanted?(_), do: false

  @doc "…and its own messages? Not the record: nobody is counted down to it."
  def voice_wanted?(%{"slug" => slug} = t), do: wanted?(t) and slug != Templates.record_slug()
  def voice_wanted?(_), do: false

  @doc """
  The event as a copy of this template starts: its name, what it is, its
  occasion and its time shape – the fields both passes read. Nothing the
  host has not said yet (no day, no place).
  """
  def event(template) when is_map(template) do
    %{
      id: nil,
      title: template["title"],
      prompt: template["description"] || template["title"],
      archetype: template["category"],
      lifecycle: template["lifecycle"],
      lifecycle_param: template["lifecycle_param"],
      location: nil,
      visibility: "link",
      language: nil,
      channel: template["channel"]
    }
  end

  @doc "What the ideas pass would be asked about a copy of this template."
  def ideas_request(template) do
    facts =
      template
      |> event()
      |> Autogenesis.CopyPass.facts_from_build()
      |> Map.merge(%{capacity: nil, cost: nil, audience: nil, channel: template["channel"]})

    IdeasPass.request(facts)
  end

  @doc "What the voice pass would be asked about a copy of this template."
  def voice_request(template) do
    page = template |> Map.get("ast", %{}) |> Templates.materialize_ast() |> Autogenesis.CopyPass.page_voice()
    VoicePass.request(event(template), page)
  end

  @doc "The template's ideas, made safe to store (nil when it has none)."
  def ideas(template) do
    case Map.get(template, @ideas_key) do
      %{} = raw ->
        clean = IdeasPass.normalize(raw)
        if clean["cards"] == [] and clean["media"] == [], do: nil, else: clean

      _ ->
        nil
    end
  end

  @doc "The template's messages, made safe to store (%{} when it has none)."
  def voice(template), do: VoicePass.keep(Map.get(template, @voice_key) || %{})

  @doc """
  Put the template's ideas and messages on a fresh copy of it. Best-effort,
  like everything else a clone carries: a copy is never worth failing over
  its extras.
  """
  def carry(template, build_id) when is_map(template) and is_integer(build_id) do
    if wanted?(template) do
      ideas = ideas(template)
      lines = voice(template)

      if ideas, do: Autogenesis.Sandbox.set_ideas(build_id, ideas)
      if map_size(lines) > 0, do: Autogenesis.Words.put_voiced(build_id, lines)

      Autogenesis.Funnel.track("template_extras_carried", %{
        build_id: build_id,
        props: %{"slug" => template["slug"], "ideas" => ideas != nil, "lines" => map_size(lines)}
      })
    end

    :ok
  rescue
    _ -> :ok
  end

  def carry(_template, _build_id), do: :ok

  @doc """
  What is wrong with a template's stored extras, as sentences – [] when
  nothing. Anything the keepers would drop is a problem: an idea no longer in
  the catalog, a media idea the keeper refuses, a message id that is not a
  voiced line any more, or a line that lost a fill-in.
  """
  def problems(template) do
    slug = template["slug"]
    raw_ideas = Map.get(template, @ideas_key)
    raw_voice = Map.get(template, @voice_key)

    cond do
      not wanted?(template) ->
        if raw_ideas || raw_voice, do: ["#{slug}: a server-owned template carries its own ideas or messages"], else: []

      true ->
        idea_problems(slug, raw_ideas) ++
          cond do
            voice_wanted?(template) -> voice_problems(slug, raw_voice)
            raw_voice -> ["#{slug}: the record carries messages nobody is sent"]
            true -> []
          end
    end
  end

  defp idea_problems(slug, nil), do: ["#{slug}: no #{@ideas_key}"]

  defp idea_problems(slug, %{} = raw) do
    clean = IdeasPass.normalize(raw)

    lost_cards = List.wrap(raw["cards"]) -- clean["cards"] -- Enum.map(clean["media"], & &1["card"])
    lost_media = length(List.wrap(raw["media"])) - length(clean["media"])

    Enum.map(lost_cards, &"#{slug}: idea #{inspect(&1)} is not in the catalog") ++
      if(lost_media > 0, do: ["#{slug}: #{lost_media} media idea(s) the keeper refuses"], else: [])
  end

  defp idea_problems(slug, _), do: ["#{slug}: #{@ideas_key} is not a map"]

  defp voice_problems(slug, nil), do: ["#{slug}: no #{@voice_key}"]

  defp voice_problems(slug, %{} = raw) do
    kept = VoicePass.keep(raw)
    for id <- Map.keys(raw) -- Map.keys(kept), do: "#{slug}: message #{id} would be thrown away"
  end

  defp voice_problems(slug, _), do: ["#{slug}: #{@voice_key} is not a map"]
end
