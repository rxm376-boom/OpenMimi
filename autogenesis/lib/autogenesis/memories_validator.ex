defmodule Autogenesis.MemoriesValidator do
  @moduledoc """
  Checks the optional top-level `"memories"` pointer — what an event left
  behind, read by the platform for the archive tile, the contribution nudge
  and the counts (see `Autogenesis.Memories` for the contract).

  WHY, and it is `AgendaValidator`'s reason exactly: the pointer is consumed
  OUTSIDE the page, where a wrong field name has no error boundary. A tile
  simply shows the artwork instead, a nudge asks for photos that are already
  there, and nothing looks broken.

  Checks (base tree only, like `PulseValidator`):

    * `"memories"` is a map with a non-empty string `source`;
    * `source` is a BARE name — a seeded state key, a derived key, or a
      collection/schema name — never a `$state.` binding;
    * `media` / `caption` / `at` / `kind`, when given, are non-empty strings;
    * when `schemas[source]` declares fields, `media` (and `caption` / `at` /
      `kind` when given) name fields it has;
    * at most one `memories` pointer, which the shape gives for free.

  ## THE MEMORIES SOURCE IS EVERYBODY'S (Sep 10 2026)

  A `scopes` rule on the declared source is REJECTED, and the reason is that
  three platform surfaces read this list and none of them can answer a
  per-viewer rule: the archive tile is composed once per EVENT, the album is
  composed ACROSS events, and the contribution counts are one number. Each had
  already been written to refuse a scoped source, which is three refusals
  standing in for a rule nobody had written down — and a fourth reader
  (`items_for/2`, the memory view) that did not refuse, so the same
  declaration would have shown a member every row while the page showed them
  their own.

  Her call, and the product argument is the one that settles it: an event's
  photographs are the one thing on the page that exists BECAUSE everybody
  contributed to it. A per-author photo wall is not a gathering, it is an
  upload box. The one legitimate case near it — a host letting pictures
  through before everybody sees them — is a platform switch with its own
  machinery (`MemoryApprovals` + `Memories.expand_gate/3`, injected at READ
  time and never declared), so a page hand-rolling it was always going to be a
  second, weaker copy.

  ANY entry, not just `row_scope`: the three readers refuse on the KEY being
  present, so a `hide_fields` rule would silently cost an event its tile and
  its album rows without withholding a single row from anybody.

  ## RESERVED NAMES (FACTS-HANDOFF §1)

  Two collections belong to the PLATFORM and a page may not declare either:
  `__memories__`, where an event's media lands when the page built no gallery
  of its own, and `__rsvp_waitlist__`, where the RSVP overflow lands when the
  page named no waitlist. Both are written by reserved channel events and read
  through their owning module, and both are DROPPED on the way out of a state
  write so they never become page state — so a page declaring one would be
  writing into a list it cannot read back, while its rows sat under the
  platform's own. The check is here rather than in two places because it is one
  rule ("a page may not declare a name the platform owns") and the list is read
  from the two owners rather than spelled again.

  NOT CHECKED, deliberately: whether the source is EPOCHAL. A page may
  legally declare per-round state and media on the same event — what it must
  not do is put the media source in the epochs block, because rollover would
  clear it. That is a cross-block rule about two declarations and it belongs
  where both are visible, so `EpochValidator` owns it.
  """

  # Stamped by the platform on every collection insert (and on array_add with
  # "attribute": true), so they are on the row whether or not the schema names
  # them. A pointer may aim at one — "at": "created_at" is the obvious and
  # correct thing for a page that did not invent a timestamp of its own — and
  # holding that against the declared fields would reject the truth.
  @platform_fields ~w(created_at created_by)

  # Read from the owners rather than spelled again here: a reserved name that
  # moved and left a copy behind is a guard that passes a page the platform
  # will then fight with.
  defp reserved do
    [Autogenesis.Memories.platform_source(), Autogenesis.Rsvps.platform_waitlist()]
  end

  def validate(%{} = ast) do
    case reserved_errors(ast) ++ pointer_errors(ast) do
      [] -> :ok
      errs -> {:error, errs}
    end
  end

  def validate(_), do: :ok

  defp reserved_errors(ast) do
    declared = map_keys(ast, "state") ++ map_keys(ast, "collections") ++ map_keys(ast, "schemas")

    for name <- reserved(), name in declared do
      ~s|"#{name}" is a reserved platform collection – the platform keeps its own rows there and drops the key out of page state, so a list of yours under that name would be invisible to the page that declared it. Call it something else.|
    end
  end

  defp pointer_errors(ast) do
    case Map.get(ast, "memories") do
      nil ->
        []

      %{} = m ->
        case check(m, ast) do
          :ok -> []
          {:error, errs} -> errs
        end

      other ->
        [~s(memories: must be a map like {"source":"photos","media":"image_url"}, got #{inspect(other)})]
    end
  end

  defp check(m, ast) do
    source = m["source"]

    source_errors =
      cond do
        not is_binary(source) or String.trim(source) == "" ->
          [~s|memories: "source" is required — the bare name of the list the photos live in|]

        String.starts_with?(source, "$") ->
          [
            ~s|memories: "source" is a BARE key ("photos"), not a binding ("#{source}") — same rule as a derived key's source|
          ]

        source not in known_lists(ast) ->
          [
            ~s|memories: "source" "#{source}" is not a seeded state key, derived key or collection on this page|
          ]

        true ->
          []
      end

    field_errors =
      [{"media", m["media"]}, {"caption", m["caption"]}, {"at", m["at"]}, {"kind", m["kind"]}]
      |> Enum.reject(fn {_, v} -> is_nil(v) end)
      |> Enum.flat_map(fn {k, v} ->
        if is_binary(v) and String.trim(v) != "",
          do: [],
          else: [~s|memories: "#{k}" names a row field, so it must be a non-empty string (got #{inspect(v)})|]
      end)

    scope_errors =
      if source_errors == [] and is_map(Map.get(ast, "scopes")) and
           Map.has_key?(ast["scopes"], source) do
        [
          ~s|memories: "#{source}" also carries a "scopes" rule, and the memories source is everybody's — the archive tile is composed once per event, the album is composed across events, and the counts are one number, so none of them can answer a per-viewer rule. Drop the scopes entry, or point "memories" at a list that has none. (Letting photos through before everybody sees them is a platform switch, not a declaration.)|
        ]
      else
        []
      end

    schema_errors =
      if source_errors == [] and field_errors == [] do
        case schema_fields(ast, source) do
          nil ->
            []

          fields ->
            [
              {"media", m["media"] || "image_url"},
              {"caption", m["caption"]},
              {"at", m["at"]},
              {"kind", m["kind"]}
            ]
            |> Enum.reject(fn {_, f} -> is_nil(f) or f in @platform_fields end)
            |> Enum.flat_map(fn {k, f} ->
              if f in fields,
                do: [],
                else: [
                  ~s|memories: "#{k}" names field "#{f}" but the "#{source}" schema has #{inspect(fields)}|
                ]
            end)
        end
      else
        []
      end

    case source_errors ++ field_errors ++ scope_errors ++ schema_errors do
      [] -> :ok
      errs -> {:error, errs}
    end
  end

  defp known_lists(ast) do
    map_keys(ast, "state") ++ map_keys(ast, "derived_keys") ++ map_keys(ast, "collections") ++
      map_keys(ast, "schemas")
  end

  defp schema_fields(ast, source) do
    case get_in(ast, ["schemas", source, "fields"]) do
      %{} = f -> Map.keys(f)
      _ -> nil
    end
  end

  defp map_keys(ast, key) do
    case Map.get(ast, key) do
      %{} = m -> Map.keys(m)
      _ -> []
    end
  end
end
