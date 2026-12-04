defmodule Autogenesis.AgentDrafts do
  @moduledoc """
  Versioned, inert authoring sessions. Only publish materializes a Build.
  Channel edits and agent edits compete on the saved design fingerprint;
  participation data is never copied into the draft or written by publish.
  """
  import Ecto.Query
  alias Ecto.Changeset
  alias Autogenesis.{Addresses, Audiences, GroupPicks, Pointers, Repo, Sandbox, Templates}
  alias Autogenesis.Builds.Draft

  alias Autogenesis.AgentDrafts.{
    Compiler,
    DeliveryProgram,
    Impacts,
    Insertions,
    NodeEdits,
    Preview,
    Receipt,
    Record,
    Tools
  }

  alias Autogenesis.Sandbox.{Build, Store}

  @writes ~w(create_draft edit_draft publish_draft save_section)
  @artwork ~w(motif motif_variant motif_display motif_display_style cover_height cover_image)
  @stored_artwork @artwork ++ ~w(cover_credit cover_ratio cover_focus cover_tone)
  @details ~w(location capacity start_time end_time time_zone rsvp_deadline language archetype)
  @lifecycle_fields ~w(lifecycle lifecycle_param)
  @time_columns ~w(lifecycle lifecycle_param lifecycle_end next_date day_by)
  @facts @details ++ @lifecycle_fields ++ ["date"]
  @bytes 512_000

  def tools, do: Tools.all()

  @doc "Native app-session review. The transport authenticates the account, and owned!/2 verifies access."
  def browser_preview(args, %{user_id: id} = actor) when is_integer(id) and is_map(args),
    do: transaction(fn -> read(:canvas, args, actor) end)

  def call(name, args, %{user_id: user_id} = actor)
      when is_binary(name) and is_map(args) and is_integer(user_id) do
    if byte_size(Jason.encode!(args)) > @bytes,
      do: fail(:request_too_large, "Document exceeds the 512 KB authoring limit.")

    if name in @writes do
      transaction(fn -> write(name, args, actor) end)
    else
      transaction(fn -> read(name, args, actor) end)
    end
  catch
    {:draft_error, code, detail} -> {:error, code, detail}
  end

  def call(_, _, _), do: {:error, :unauthorized, "A verified Mimi account is required."}

  defp transaction(fun) do
    case Repo.transaction(fn ->
           try do
             fun.()
           catch
             {:draft_error, code, detail} -> Repo.rollback({code, detail})
           end
         end) do
      {:ok, result} -> {:ok, result}
      {:error, {code, detail}} -> {:error, code, detail}
    end
  end

  defp fail(code, detail), do: throw({:draft_error, code, detail})

  defp write(name, args, actor) do
    key = args["idempotency_key"]

    unless is_binary(key) and byte_size(key) in 1..150,
      do: fail(:invalid_request, "Supply an idempotency_key (1–150 bytes).")

    client = to_string(actor[:client_id] || "mimi")
    # Two concurrent first calls have no receipt row to lock. Acquire the same
    # transaction-level lock for their actor/client/key before inspecting it.
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      digest({actor.user_id, client, key})
    ])

    hash = digest({name, args})

    case Repo.get_by(Receipt, actor_id: actor.user_id, client_id: client, key: key) do
      nil ->
        result = mutate(name, args, actor)

        Repo.insert!(%Receipt{
          actor_id: actor.user_id,
          client_id: client,
          key: key,
          request_hash: hash,
          result: result,
          draft_id: result["draft_id"]
        })

        result

      %Receipt{request_hash: ^hash} = receipt ->
        owned!(receipt.draft_id, actor)
        receipt.result

      _ ->
        fail(:idempotency_conflict, "This key was already used for a different request.")
    end
  end

  defp read("list_saved_sections", _, actor), do: %{"sections" => Autogenesis.SavedSections.list(actor.user_id)}

  defp read("list_templates", args, _) do
    q = args["query"] || ""
    limit = args["limit"] || 15

    unless is_binary(q) and is_integer(limit) and limit in 1..100,
      do: fail(:invalid_request, "Invalid query or limit.")

    needle = q |> String.trim() |> String.downcase()

    matching =
      Templates.list_summaries()
      |> Enum.filter(fn t ->
        text = "#{t["title"]} #{t["slug"]} #{Enum.join(t["tags"], " ")}"
        String.contains?(String.downcase(text), needle)
      end)
      |> Enum.sort_by(fn t ->
        {String.downcase(t["slug"]) != needle,
         not String.starts_with?(String.downcase(t["title"]), needle), t["title"]}
      end)

    summaries =
      for template <- Enum.take(matching, limit) do
        template
        |> Map.take(~w(slug title description category))
        |> Map.update("description", "", &String.slice(&1 || "", 0, 160))
      end

    %{
      "templates" => summaries,
      "matched" => length(matching),
      "shells" => Map.keys(Templates.shell_slugs())
    }
  end

  defp read(name, args, actor)
       when name in [:canvas, "get_draft", "validate_draft", "preview_draft"] do
    {d, b} = owned!(args["draft_id"], actor)
    surface = Map.get(args, "surface", "internal")

    unless surface in ~w(internal external),
      do: fail(:invalid_surface, "Expected internal or external.")

    if args["revision"] != nil and args["revision"] != d.revision, do: stale!(d)
    tree = Compiler.surface(d.document, surface)

    case name do
      "validate_draft" ->
        base = baseline(b)

        errors =
          Compiler.diagnostics(d.document, base, Map.get(d.facts, "_starter_mounts", %{})) ++
            scope_errors(base, d.document)

        Map.merge(summary(d), %{
          "valid" => errors == [],
          "diagnostics" => errors,
          "impacts" => Impacts.list(b, base, d.document, d.revision)
        })

      preview when preview in [:canvas, "preview_draft"] ->
        mode = Map.get(args, "mode", "host")

        unless mode in ~w(host new going),
          do: fail(:invalid_request, "Expected host, new, or going.")

        surface = if mode == "host", do: surface, else: "external"

        receipt =
          Map.merge(summary(d), %{
            "read_only" => true,
            "mode" => mode,
            "surface" => surface,
            "preview_url" => preview_url(d, mode, surface)
          })

        if preview == :canvas do
          build = %{projected!(b, d, actor) | title: d.title}

          receipt
          |> Map.merge(Preview.render(d.document, build, facts_for(d, b), actor, mode, surface))
          |> Map.put("appearance", appearance(d, b, actor))
        else
          receipt
        end

      "get_draft" ->
        case Map.get(args, "view", "outline") do
          "outline" ->
            limit = Map.get(args, "limit", 10)
            offset = Map.get(args, "offset", 0)

            unless is_integer(offset) and offset >= 0 and is_integer(limit) and limit in 1..40,
              do: fail(:invalid_request, "Use offset >= 0 and limit 1–40.")

            Map.merge(summary(d), %{
              "outline" => Compiler.outline(tree, offset, limit),
              "facts" => facts_for(d, b),
              "surfaces" => Enum.map(Compiler.surfaces(d.document), &elem(&1, 0))
            })

          "document" ->
            Map.merge(summary(d), %{"document" => tree, "facts" => facts_for(d, b)})

          view when view in ~w(node screen seed definition) ->
            case NodeEdits.read(tree, args) do
              {:ok, result} ->
                Map.merge(summary(d), Map.put(result, "surface", surface))

              {:error, reason} ->
                fail(reason, "Check the requested surface and #{view} selector.")
            end

          _ ->
            fail(:invalid_request, "Expected view outline, node, screen, seed, definition or document.")
        end
    end
  end

  defp read(_, _, _), do: fail(:unknown_tool, "Unknown draft tool.")

  defp mutate("create_draft", args, actor) do
    sources = Enum.filter(~w(event_id shell template_slug), &Map.has_key?(args, &1))
    if length(sources) > 1, do: fail(:invalid_request, "Choose exactly one starting point.")

    if "event_id" in sources and is_list(actor[:scopes]) and "events:write" not in actor.scopes,
      do: fail(:forbidden, "Editing an existing event requires events:write.")

    b = if "event_id" in sources, do: editable!(args["event_id"], actor)

    template =
      case sources do
        ["shell"] ->
          Templates.shell_for(args["shell"]) || fail(:not_found, "Unknown shell.")

        ["template_slug"] ->
          slug = args["template_slug"]
          if Templates.server_owned_slug?(slug), do: fail(:not_found, "Unknown gallery template.")
          Templates.get_by_slug(slug) || fail(:not_found, "Unknown gallery template.")

        _ ->
          nil
      end

    title =
      valid_title!(
        args["title"] || (b && b.title) || (template && template["title"]) || "Untitled event"
      )

    inherited =
      if template && template["category"] in Build.valid_archetypes(),
        do: %{"archetype" => template["category"]},
        else: %{}

    facts = Map.merge(inherited, facts!(args["facts"] || %{}))
    facts =
      if template do
        art = Map.new(Templates.artwork_attrs(template), fn {k, v} -> {Atom.to_string(k), v} end)
        Map.put(facts, "artwork", Map.take(art, @artwork))
      else
        facts
      end

    doc =
      cond do
        b -> baseline(b)
        template -> Compiler.from_template(template, title)
        true -> Compiler.blank(title)
      end

    d = %Record{
      owner_id: actor.user_id,
      build_id: b && b.id,
      title: title,
      facts: facts,
      document: doc,
      base_fingerprint: b && design_fingerprint(b)
    }

    prepared = prepare(d, b, actor)

    # Only the server's gallery can certify its original first-open program.
    # Reserved facts cannot be set by create_draft or set_facts.
    mounts = if template, do: Compiler.starter_mounts(prepared.document), else: %{}

    facts =
      if mounts == %{},
        do: prepared.facts,
        else: Map.put(prepared.facts, "_starter_mounts", mounts)

    %{prepared | facts: facts, delivery_baseline: delivery_program(prepared.document)}
    |> Repo.insert!()
    |> summary()
  end

  defp mutate(name, args, actor) do
    {d, b} = owned!(args["draft_id"], actor)
    if d.published, do: fail(:already_published, "Start a new draft from the published event.")
    if args["base_revision"] != d.revision, do: stale!(d)

    case name do
      "save_section" ->
        surface = Map.get(args, "surface", "internal")
        unless surface in ~w(internal external), do: fail(:invalid_surface, "Expected internal or external.")
        tree = Compiler.surface(d.document, surface)
        case Autogenesis.SavedSections.save(actor.user_id, tree, args["nid"], args["name"]) do
          {:ok, section} -> Map.put(summary(d), "section", section)
          {:error, reason} -> fail(:invalid_section, reason)
        end

      "edit_draft" ->
        ops = args["operations"]

        unless is_list(ops) and length(ops) in 1..32,
          do: fail(:invalid_request, "Supply 1–32 operations.")

        {insertions, edited} = Enum.map_reduce(Enum.with_index(ops), d, &apply_indexed_op(&1, &2, actor))
        document = Compiler.finalize_node_edits(d.document, edited.document, ops)
        next = prepare(%{edited | document: document}, b, actor)

        # Named definitions can refer to other operations in the same edit. Check the
        # completed batch, so dangling controls or forbidden effects never commit.
        if Enum.any?(ops, &(&1["op"] in ["set_definition", "remove_definition"])) do
          diagnostics = Compiler.diagnostics(next.document, d.document, Map.get(d.facts, "_starter_mounts", %{}))
          if diagnostics != [], do: fail(:invalid_edit, %{"diagnostics" => diagnostics})
        end

        if byte_size(Jason.encode!(next.document)) > @bytes,
          do: fail(:request_too_large, "The resulting draft exceeds the document limit.")

        attrs = %{
          document: next.document,
          facts: next.facts,
          title: next.title,
          revision: d.revision + 1
        }

        saved = d |> Changeset.change(attrs) |> Repo.update!()
        Insertions.attach(summary(saved), saved.document, Enum.reject(insertions, &is_nil/1))

      "publish_draft" ->
        publish!(d, b, actor, Map.get(args, "confirmed_impacts", []))
    end
  end

  defp apply_indexed_op({op, index}, draft, actor) do
    case apply_owned_op(op, draft, actor) do
      {next, nid} ->
        receipt = %{
          "recipe" => op["recipe"],
          "surface" => Map.get(op, "surface", "internal"),
          "nid" => nid,
          "index" => index
        }

        {receipt, next}

      next ->
        {nil, next}
    end
  catch
    {:draft_error, code, detail} ->
      context = if is_map(op), do: Map.take(op, ~w(op surface nid anchor_nid)), else: %{}
      details = if is_map(detail), do: detail, else: %{"message" => detail}
      fail(code, context |> Map.merge(details) |> Map.put("index", index))
  end

  defp apply_owned_op(%{"op" => "insert_saved_section"} = op, draft, actor) do
    surface = Map.get(op, "surface", "internal")
    unless surface in ~w(internal external), do: fail(:invalid_surface, "Expected internal or external.")
    if op["enable_delivery"] == true && is_list(actor[:scopes]) && "messages:send" not in actor.scopes,
      do: fail(:insufficient_scope, "Enabling this section's delivery requires messages:send.")

    options = Map.take(op, ~w(id settings enable_delivery))
      |> Map.put(:reserved_names, Autogenesis.SavedSections.Fragment.reserved_names(draft.document))
      |> Map.merge(%{"anchor" => op["anchor_nid"], "placement" => Map.get(op, "position", "after")})
    tree = Compiler.surface(draft.document, surface)

    case Autogenesis.SavedSections.install_owned(actor.user_id, tree, options) do
      {:ok, updated} -> %{draft | document: Audiences.splice(draft.document, surface, updated)}
      {:error, reason} -> fail(:invalid_section, reason)
    end
  end

  defp apply_owned_op(op, draft, _actor), do: apply_op(op, draft)

  defp apply_op(%{"op" => "set_facts", "facts" => attrs}, d) do
    facts = facts!(attrs)

    previous =
      cond do
        Map.has_key?(facts, "date") -> Map.drop(d.facts, @lifecycle_fields)
        Enum.any?(@lifecycle_fields, &Map.has_key?(facts, &1)) -> Map.delete(d.facts, "date")
        true -> d.facts
      end

    %{d | facts: Map.merge(previous, facts)}
  end

  defp apply_op(%{"op" => "set_artwork", "artwork" => attrs}, d) when is_map(attrs) do
    if Map.keys(attrs) -- @artwork != [], do: fail(:invalid_artwork, "Unknown artwork field.")
    %{d | facts: Map.update(d.facts, "artwork", attrs, &Map.merge(&1, attrs))}
  end

  defp apply_op(%{"op" => "set_title", "title" => title}, d),
    do: %{d | title: valid_title!(title)}

  defp apply_op(%{} = op, d) do
    case Compiler.edit_with_receipt(d.document, op) do
      {:ok, doc, nil} ->
        %{d | document: doc}

      {:ok, doc, nid} ->
        {%{d | document: doc}, nid}

      {:error, %{} = detail} ->
        fail(:invalid_edit, detail)

      {:error, reason} ->
        fail(:invalid_edit, %{
          "op" => op["op"],
          "diagnostics" => if(is_atom(reason), do: Atom.to_string(reason), else: reason)
        })
    end
  end

  defp apply_op(_, _), do: fail(:invalid_edit, "Expected an operation object.")

  defp prepare(d, b, actor) do
    next = projected!(b, d, actor)
    wanted = GroupPicks.wanted(next)

    {tree, _} =
      GroupPicks.ensure(Audiences.base(d.document), wanted,
        round: GroupPicks.round_vote?(next),
        several: Build.tbd_several?(next),
        build: next
      )

    doc =
      Audiences.splice(
        d.document,
        "internal",
        Autogenesis.AI.ContentPasses.lower_content(tree, %{})
      )

    if Enum.any?(wanted, &(!GroupPicks.present?(tree, &1))),
      do: fail(:invalid_document, "The event's time shape requires a reachable group vote.")

    %{d | document: doc}
  end

  defp projected!(b, d, actor) do
    current = b || %Build{owner_id: actor.user_id}
    facts = d.facts
    life = time_projection!(current, facts)

    if b && current.lifecycle != life.lifecycle && b.owner_id != actor.user_id,
      do: fail(:forbidden, "Only the owner can change the type of event.")

    if b && GroupPicks.votes_at_stake(b, Map.take(life, [:lifecycle, :lifecycle_param])),
      do:
        fail(
          :needs_confirmation,
          "Resolve the existing guest votes before changing the event's lifecycle."
        )

    current =
      apply_changes!(
        Sandbox.event_details_changeset(life, Map.take(facts, @details), preview: true)
      )

    artwork = Map.get(facts, "artwork", %{})

    artwork =
      case artwork do
        %{"motif" => raw} when not is_nil(raw) ->
          case Autogenesis.Motif.parse(raw) do
            {:ok, spec} -> Map.put(artwork, "motif", spec)
            {:error, _} -> fail(:invalid_artwork, "The motif needs valid layers and a ground.")
          end

        _ ->
          artwork
      end

    artwork =
      if Map.has_key?(artwork, "motif_display_style"),
        do:
          Map.update!(artwork, "motif_display_style", &Autogenesis.Motif.Display.sanitize_style/1),
        else: artwork

    artwork =
      case Map.fetch(artwork, "cover_image") do
        {:ok, url} when url != current.cover_image ->
          cond do
            photo = Autogenesis.TemplatePhotos.for_cover(url) ->
              Map.merge(artwork, %{"cover_credit" => photo.credit, "cover_ratio" => photo.ratio,
                                   "cover_focus" => nil, "cover_tone" => nil})

            url in [nil, ""] or (is_binary(url) and Autogenesis.Uploads.our_url?(url)) ->
              Map.merge(artwork, %{"cover_credit" => nil, "cover_ratio" => nil,
                                   "cover_focus" => nil, "cover_tone" => nil})

            true -> fail(:invalid_artwork, "Choose a Mimi upload or a template photo for the cover.")
          end

        _ -> artwork
      end

    apply_changes!(Build.motif_changeset(current, artwork))
  end

  defp time_projection!(current, facts) do
    life = Map.take(facts, @lifecycle_fields)
    date = facts["date"]
    kind = life["lifecycle"] || current.lifecycle
    param = Map.get(life, "lifecycle_param", current.lifecycle_param)

    cond do
      life == %{} and not Map.has_key?(facts, "date") ->
        current

      current.id == nil or current.lifecycle == nil ->
        {kind, param} = if Map.has_key?(facts, "date"), do: {"dated", date}, else: {kind, param}

        if kind == "dated" and not valid_date?(param),
          do: fail(:invalid_facts, "Expected ISO date.")

        if kind == "recurring" and not (is_binary(param) and Autogenesis.Cadence.valid?(param)),
          do: fail(:invalid_facts, "Expected a valid cadence.")

        apply_changes!(
          Build.lifecycle_changeset(current, %{lifecycle: kind, lifecycle_param: param})
        )

      true ->
        change =
          cond do
            Map.has_key?(facts, "date") ->
              %{"date" => date}

            kind != current.lifecycle ->
              %{"shape" => %{"to" => kind, "date" => param, "cadence" => param}}

            kind == "dated" ->
              %{"date" => param}

            kind == "recurring" ->
              %{"cadence" => param}

            true ->
              %{}
          end

        case Autogenesis.FactChange.normalize(current, change) do
          {:ok, normalized} -> project_time_change!(current, normalized)
          {:clone, _} -> fail(:new_event_required, "Create a new event for this occasion.")
          {:error, reason} -> fail(:invalid_facts, reason)
        end
    end
  end

  defp project_time_change!(b, %{"shape" => shape}) do
    kind = shape["to"]
    today = Autogenesis.FactChange.owner_today(b)
    previous = if b.lifecycle == "dated", do: Autogenesis.Occurrence.date_of(b.lifecycle_param)

    if kind == "recurring" && previous && Date.before?(previous, today),
      do:
        fail(
          :round_archive_required,
          "Use the event's Make it repeat operation to archive attendance as round one."
        )

    param =
      case kind do
        "recurring" -> shape["cadence"]
        "dated" -> shape["date"]
        "tbd" -> if(b.lifecycle == "recurring", do: "recurring")
      end

    attrs = %{lifecycle: kind, lifecycle_param: param, lifecycle_end: shape["ends_on"]}

    attrs =
      if kind == "recurring" && previous &&
           Autogenesis.Cadence.next_occurrence(param, today) != previous,
         do: Map.put(attrs, :next_date, Date.to_iso8601(previous)),
         else: attrs

    apply_changes!(Build.lifecycle_changeset(b, attrs))
  end

  defp project_time_change!(%{lifecycle: "tbd"} = b, %{"date" => date}),
    do: apply_changes!(Build.lifecycle_changeset(b, %{lifecycle: "dated", lifecycle_param: date}))

  defp project_time_change!(b, change) do
    attrs = Sandbox.when_changes(b, Autogenesis.FactChange.time_attrs(change))
    apply_changes!(Build.lifecycle_changeset(b, attrs))
  end

  defp facts!(facts) when is_map(facts) do
    unknown = Map.keys(facts) -- @facts
    if unknown != [], do: fail(:invalid_facts, %{"unknown_fields" => unknown})

    if Map.has_key?(facts, "date") and
         (Map.has_key?(facts, "lifecycle") or Map.has_key?(facts, "lifecycle_param")),
       do: fail(:invalid_facts, "Choose date or lifecycle/lifecycle_param.")

    facts
  end

  defp facts!(_), do: fail(:invalid_facts, "Expected a facts object.")
  defp valid_date?(s) when is_binary(s), do: match?({:ok, _}, Date.from_iso8601(s))
  defp valid_date?(_), do: false

  defp apply_changes!(changeset) do
    if changeset.valid?,
      do: Changeset.apply_changes(changeset),
      else: fail(:invalid_facts, Changeset.traverse_errors(changeset, fn {msg, _} -> msg end))
  end

  defp valid_title!(s) when is_binary(s) do
    if String.trim(s) == "" or byte_size(s) > 200,
      do: fail(:invalid_title, "Supply a title of 1–200 bytes.")

    String.trim(s)
  end

  defp valid_title!(_), do: fail(:invalid_title, "Expected a title.")

  defp appearance(d, b, actor) do
    build = %{projected!(b, d, actor) | raw_code: Jason.encode!(d.document)}

    %{
      "artwork" => Autogenesis.Motif.artwork(build),
      "motif" => AutogenesisWeb.ChannelSerializers.motif_map(build),
      "ground" => AutogenesisWeb.ChannelSerializers.ground_map(build)
    }
  end

  defp facts_for(d, b) do
    view = projected!(b, d, %{user_id: d.owner_id})

    for field <- @details ++ @time_columns,
        value = Map.fetch!(view, String.to_existing_atom(field)),
        value != nil,
        into: %{},
        do: {field, value}
  end

  defp publish!(d, b, actor, confirmed) do
    if b &&
         (design_fingerprint(b) != d.base_fingerprint or Draft.rewriting?(b.id) or
            Draft.has_changes?(Draft.get(b.id))),
       do:
         fail(
           :event_changed,
           "The event or its open host edits changed. Reopen from the current event."
         )

    base = baseline(b)
    check_delivery_scope!(actor, d)

    diagnostics =
      Compiler.diagnostics(d.document, base, Map.get(d.facts, "_starter_mounts", %{})) ++
        scope_errors(base, d.document)

    if diagnostics != [], do: fail(:invalid_document, %{"diagnostics" => diagnostics})
    impacts = Impacts.list(b, base, d.document, d.revision)

    unless is_list(confirmed) and Enum.sort(confirmed) == Enum.sort(Enum.map(impacts, & &1["id"])),
      do:
        fail(:data_review_required, %{
          "impacts" => impacts,
          "message" =>
            "Keep the existing storage keys to display saved participation. Confirm these impact IDs only to retire access to the stored values and records."
        })

    view = projected!(b, d, actor)
    old = if b, do: decode!(b.raw_code), else: %{}
    compiled = Compiler.for_storage(d.document, old, fn n -> runtime_words(b, n) end)
    {code, _} = Pointers.prune_json(Jason.encode!(compiled))

    changeset =
      Build.changeset(b || %Build{}, %{
        prompt: if(b, do: b.prompt, else: d.title),
        raw_code: code,
        title: d.title,
        owner_id: view.owner_id
      })

    changeset =
      Enum.reduce(@stored_artwork ++ @details ++ @time_columns ++ ["check_in"], changeset, fn field,
                                                                                       cs ->
        key = String.to_existing_atom(field)
        Changeset.put_change(cs, key, Map.get(view, key))
      end)

    changeset = if b, do: changeset, else: Changeset.put_change(changeset, :visibility, "private")
    event = Repo.insert_or_update!(changeset)
    if b, do: Autogenesis.AgentAutomations.Reminder.reconcile(event.id, compiled)

    material_changed =
      b != nil and Autogenesis.Announce.snapshot(b) != Autogenesis.Announce.snapshot(event)

    event =
      if material_changed do
        {:ok, settled} = Sandbox.announce_change({:ok, event}, b, strict: true)

        if b.lifecycle == "tbd" and event.lifecycle in ["dated", "recurring"],
          do:
            Autogenesis.AutoChase.mark_since(event.id, Autogenesis.Occurrence.event_today(event))

        Autogenesis.HostAudience.maybe_tell_followers(settled)
        settled
      else
        event
      end

    count = Sandbox.count_app_versions_for_build(event.id)

    count =
      if count == 0 && b && is_binary(b.raw_code) do
        version!(event, 1, b.raw_code, "Original")
        1
      else
        count
      end

    author =
      if actor[:source] == :native_page_editor, do: "Page editor", else: "Personal agent edit"

    version!(event, count + 1, code, author)

    %{build_id: event.id, revision: d.revision + 1, published: true}
    |> then(&Changeset.change(d, &1))
    |> Repo.update!()
    |> then(fn saved ->
      %{
        "build_id" => event.id,
        "refresh_details" => map_size(Map.take(d.facts, @details)) > 0,
        "event_revision" => event.revision || 0
      }
      |> Autogenesis.AgentDrafts.PublishWorker.new()
      |> Oban.insert!()

      summary(saved)
      |> Map.merge(%{
        "event_id" => event.id,
        "visibility" => event.visibility,
        "event_url" => Addresses.url_for(event)
      })
    end)
  end

  # Publication can install work that sends later. Ordinary starter behavior and
  # previously approved programs already belong to the event. An agent needs
  # messaging authority to introduce or rewire delivery in a custom program.
  defp check_delivery_scope!(%{scopes: scopes}, draft) when is_list(scopes) do
    unless "messages:send" in scopes or not has_delivery?(draft.document) or
             delivery_program(draft.document) == draft.delivery_baseline do
      fail(:forbidden, "Publishing this change to event messages requires messages:send.")
    end
  end

  defp check_delivery_scope!(_, _), do: :ok

  defp has_delivery?(doc) do
    Enum.any?(Compiler.surfaces(doc), fn {_, tree} ->
      DeliveryProgram.sends?(Map.delete(tree, "suggested_reminders"))
    end)
  end

  defp delivery_program(doc) do
    Compiler.surfaces(doc)
    |> Enum.map(fn {surface, tree} -> {surface, DeliveryProgram.project(tree)} end)
    |> Enum.sort()
    |> digest()
  end

  # A complete surface rewrite must preserve any existing visibility promises
  # for shared data. Collection and seed data stay in the live runtime.
  defp scope_errors(base, next) do
    # A previously linked external surface inherited the base's protections.
    # Forking may change the presentation, while existing data keeps its grants.
    for name <- ~w(internal external),
        {key, scope} <- Compiler.surface(base, name)["scopes"] || %{},
        get_in(Compiler.surface(next, name), ["scopes", key]) != scope,
        do: %{
          "code" => "scope_change",
          "surface" => name,
          "path" => ["scopes", key],
          "message" => "Keep the existing read policy for this data source."
        }
  end

  defp version!(event, n, code, label) do
    case Sandbox.create_app_version(%{
           build_id: event.id,
           version_number: n,
           raw_code: code,
           prompt: label
         }) do
      {:ok, version} -> version
      {:error, _} -> fail(:version_conflict, "Version history changed during publication.")
    end
  end

  defp owned!(id, actor) do
    unless is_integer(id) and id > 0, do: fail(:invalid_request, "Invalid draft_id.")

    d =
      Repo.one(
        from(d in Record, where: d.id == ^id and d.owner_id == ^actor.user_id, lock: "FOR UPDATE")
      )

    unless d, do: fail(:not_found, "Draft not found.")
    {d, if(d.build_id, do: editable!(d.build_id, actor))}
  end

  defp editable!(id, actor) do
    unless is_integer(id) and id > 0, do: fail(:invalid_request, "Invalid event_id.")
    b = Repo.one(from(b in Build, where: b.id == ^id, lock: "FOR UPDATE"))
    unless b && Sandbox.host?(b, actor.user_id), do: fail(:not_found, "Editable event not found.")
    b
  end

  defp baseline(nil), do: %{}

  defp baseline(b),
    do: Compiler.author_document(decode!(b.raw_code), fn name -> runtime_words(b, name) end)

  defp decode!(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = tree} -> tree
      _ -> fail(:invalid_document, "Event has no editable page.")
    end
  end

  defp decode!(_), do: fail(:invalid_document, "Event has no editable page.")

  defp runtime_words(nil, _), do: %{}

  defp runtime_words(b, surface) do
    key = if surface == "internal", do: "app_state", else: "app_state:" <> surface

    live = Store.get_raw(b.id, key, %{}) || %{}
    tree = Compiler.surface(decode!(b.raw_code), surface)
    words = Map.new(Autogenesis.WordsEdit.host_words(tree, live))
    live |> Map.filter(fn {k, _} -> Regex.match?(~r/^_c\d+$/, k) end) |> Map.merge(words)
  end

  @doc "Hash of the saved design and host-managed words, scoped independently of guest activity."
  def design_fingerprint(b) do
    meta =
      Map.take(b, [
        :visibility,
        :share_with,
        :guest_privacy,
        :guest_list,
        :invite_policy,
        :team_id | Enum.map(@artwork ++ @details ++ @time_columns, &String.to_existing_atom/1)
      ])

    digest(
      {b.title, b.raw_code, meta, runtime_words(b, "internal"), runtime_words(b, "external")}
    )
  end

  defp digest(value),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
      |> Base.encode16(case: :lower)

  defp stale!(d),
    do: fail(:stale_revision, %{"current_revision" => d.revision, "draft_id" => d.id})

  defp summary(d),
    do: %{
      "draft_id" => d.id,
      "revision" => d.revision,
      "title" => d.title,
      "published" => d.published,
      "event_id" => d.build_id,
      "preview_url" => preview_url(d, "host", "internal")
    }

  defp preview_url(d, mode, surface) do
    frontend =
      Application.fetch_env!(:autogenesis, :urls)
      |> Keyword.fetch!(:frontend)
      |> String.trim_trailing("/")

    query = %{"revision" => d.revision}
    query = if mode == "host", do: query, else: Map.put(query, "mode", mode)
    query = if surface == "internal", do: query, else: Map.put(query, "surface", surface)
    "#{frontend}/agent/drafts/#{d.id}/preview?" <> URI.encode_query(query)
  end
end
