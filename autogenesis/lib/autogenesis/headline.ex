defmodule Autogenesis.Headline do
  @moduledoc """
  EVENT-PAGE-PLAN §3 — THE PAGE'S BIG TITLE FOLLOWS THE EVENT'S NAME.

  The shells open on the page's own headline, `$state.event_name`, an
  EditInline the host can retype in place. Everything else about the event –
  the link preview, the share card, the rail, every email – carries the
  event's NAME (`builds.title`). The two used to be separate from the first
  minute, so a host who renamed "Friendsgiving" to "Friendsgiving at Ana's"
  in settings saw the new name everywhere except the top of their own page.

  THE RULE (owner, Sep 21 2026): the headline follows the name, unless the
  host typed their own headline on the page. Both are real wants – most hosts
  want one name, and a host who wrote "The big one 🦃" over the page means it.

  HOW IT TELLS THE TWO APART: the platform remembers the last headline IT
  wrote (the `headline` row – at create, after the copy pass, and at every
  rename it follows). A headline that still reads exactly that, or the old
  name, or the shell's placeholder, is the platform's own words and takes the
  new name. Anything else was written by somebody – the host in place, the
  host through Ask Mimi, a co-host – and is left alone. No marker on the
  write path, so no door can forget to set one.

  `event_name` is the shells' headline key and the most common one in the
  corpus (CopyPass measured it at 49% of routable templates). A page without
  it has no headline for the name to follow, and nothing happens.
  """

  alias Autogenesis.Builds.StateServer
  alias Autogenesis.Sandbox.Store

  @key "event_name"
  @row "headline"
  # What a shell says before anybody has named the event.
  @placeholders ["", "Your event"]

  @doc "The page-state key the headline lives in."
  def key, do: @key

  @doc """
  At create, after the copy pass: a headline still on the shell's placeholder
  takes the event's name, and whatever the page opens with is remembered as
  the platform's own words. Returns the AST.
  """
  def settle(%{"state" => %{@key => current} = state} = ast, build_id, title)
      when is_binary(current) do
    name = clean(title)
    value = if placeholder?(current) and name != "", do: name, else: current
    remember(build_id, value)
    %{ast | "state" => Map.put(state, @key, value)}
  end

  def settle(ast, _build_id, _title), do: ast

  @doc """
  After a rename: move the page's headline to `new_title` wherever it is still
  the platform's own words. `old_title` is the name before the rename.
  Best-effort – a rename never fails over its page.
  """
  def follow_rename(build, old_title, new_title) do
    name = clean(new_title)

    if name != "" and clean(old_title) != name do
      ours = [clean(old_title), remembered(build.id)] |> Enum.reject(&is_nil/1)
      seed = seed_of(build)

      moved =
        Enum.map(surfaces(build.id), fn surface ->
          {:ok, moved} =
            StateServer.update_on(build.id, surface, fn stored ->
              current_state = if map_size(stored) > 0, do: stored, else: seed

              case Map.get(current_state, @key) do
                h when is_binary(h) ->
                  if placeholder?(h) or clean(h) in ours do
                    next = Map.put(current_state, @key, name)
                    {next, next}
                  else
                    {stored, nil}
                  end

                _ ->
                  {stored, nil}
              end
            end)

          # Every open screen of the event sees the page's title move with
          # the name – the host renaming in Make it yours most of all, who
          # otherwise read the template's name over their own until a reload
          # (WALK-LOG Journey 37, Part 1 #2).
          if is_map(moved) do
            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              "build_#{build.id}",
              {:app_state_changed, surface, moved}
            )
          end

          is_map(moved)
        end)

      if Enum.any?(moved), do: remember(build.id, name)
      Enum.any?(moved)
    else
      false
    end
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  @doc """
  A GALLERY CLONE OPENS ON ITS OWN NAME (walk, Journey 11). The template's
  headline is sample words ("Launch Night" on the Launch Party), and nothing
  ever settled it: the Details chip said one name, the page another, and
  renaming the event moved neither. At the clone the headline takes the
  event's name; `own/2` then remembers it as the platform's words, so every
  later rename carries it along.
  """
  def adopt(%{"state" => %{@key => current} = state} = ast, title) when is_binary(current) do
    case clean(title) do
      "" -> ast
      name -> %{ast | "state" => Map.put(state, @key, name)}
    end
  end

  def adopt(ast, _title), do: ast

  @doc "Remember `value` as the headline the platform itself wrote."
  def own(build_id, value), do: remember(build_id, clean(value))

  @doc "The headline the page shows now (its live value, else its seed), or nil."
  def live(build_id) when is_integer(build_id) do
    case Store.get_raw(build_id, "app_state") do
      %{@key => h} when is_binary(h) -> h
      _ -> build_id |> Autogenesis.Sandbox.get_build!() |> seed_of() |> Map.get(@key)
    end
  rescue
    _ -> nil
  end

  def live(_), do: nil

  @doc """
  THE NAME FOLLOWS THE HEADLINE, the other way round (owner, Oct 2 2026; walk
  Journey 13). A host who typed "Jess & Theo's Friendsgiving" over the page's
  big title saw it on the page only – the home card, the top bar, the join
  sheet and every email still said "Friendsgiving". When the headline and the
  name were one (the headline read exactly the event's name), a new headline
  the host saves IS a rename. When they had already parted – the host gave
  the page words of its own – they stay apart, as the rename rule above keeps
  them. Called as a draft's overrides fold into the live event, with the
  headline as it read before. Returns the new name, or nil.
  """
  def name_follows(build_id, before, overrides) when is_integer(build_id) and is_map(overrides) do
    with new when is_binary(new) <- Map.get(overrides, @key),
         name when name != "" <- clean(new),
         build <- Autogenesis.Sandbox.get_build!(build_id),
         true <- clean(before) == clean(build.title) and name != clean(build.title),
         {:ok, renamed} <- Autogenesis.Sandbox.update_build(build, %{title: name}) do
      remember(build_id, name)
      # Every open screen of the event hears it, as from the rename door.
      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:title_changed, renamed})

      Autogenesis.Funnel.track("event_renamed_from_headline", %{build_id: build_id, user_id: build.owner_id, props: %{}})

      name
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def name_follows(_build_id, _before, _overrides), do: nil

  @doc "The last headline the platform wrote for this event, or nil."
  def remembered(build_id) do
    case Store.get_raw(build_id, @row) do
      %{"value" => v} when is_binary(v) -> clean(v)
      _ -> nil
    end
  end

  defp remember(build_id, value) when is_integer(build_id) and is_binary(value) do
    Store.put(build_id, @row, %{"value" => value})
  rescue
    _ -> :ok
  end

  defp remember(_, _), do: :ok

  # The internal surface always; the external one only where it has state of
  # its own (Store row `app_state:external`), because writing a fresh row
  # there would fork a surface that was reading the seed.
  defp surfaces(build_id) do
    external? = is_map(Store.get_raw(build_id, "app_state:external"))
    if external?, do: ["internal", "external"], else: ["internal"]
  end

  defp seed_of(%{raw_code: json}) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{"state" => %{} = state}} -> state
      _ -> %{}
    end
  end

  defp seed_of(_), do: %{}

  defp placeholder?(h), do: clean(h) in @placeholders

  defp clean(v) when is_binary(v), do: String.trim(v)
  defp clean(_), do: ""
end
