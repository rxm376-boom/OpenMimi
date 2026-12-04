defmodule Autogenesis.ShareArt do
  @moduledoc """
  THE PICTURES THAT LEAVE THE PLATFORM, DRAWN ONCE (MEDIA-AUDIT S2, Sep 28 2026).

  A link preview, an email header and a poster are drawn by an external
  renderer (resvg) and kept in storage under a key that names everything on
  them. They used to be drawn at the moment a chat app first asked – the worst
  moment there is, because the first paste of a link into a group chat is when
  the preview matters most, and a crawler that waits a few seconds and gives up
  shows nothing. And ten crawlers asking at once (the same link in ten chats)
  started ten renders of the same picture, with nothing capping how many ran
  together.

  This module is the one door all three come through:

    * ONE RENDER PER PICTURE. Callers asking for a key that is already being
      drawn wait on that drawing instead of starting another.
    * A CAP on how many renders run at once (`@max_running`); the rest queue.
    * THE LAST GOOD PICTURE when a render is slow. A caller may pass
      `deadline:` and `stale:` – past the deadline it is answered with the
      picture last drawn for that surface (a day-old countdown beats no
      preview), and the render carries on and fills the cache for the next
      request.
    * DRAWN AHEAD (`warm_later/1`): when a host opens their event or changes
      what the pictures show, the card and poster are drawn in the background,
      so a crawler normally finds them already made. Scheduled HERE, in
      memory, and not as a database job: it is asked for on paths a host
      waits on (opening their event, Save), and a cast costs them nothing.

  Storage is `ShareCard.cache_get/1` / `cache_put/2` – one bucket, one failure
  policy. Nothing here is required for correctness: without the process (a
  test that stops it, a node mid-boot) a caller simply renders inline.
  """

  use GenServer

  require Logger

  alias Autogenesis.ShareCard

  @max_running max(2, div(System.schedulers_online(), 2))
  @call_timeout 30_000

  # ── API ──────────────────────────────────────────────────────────────────

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc """
  The picture at `key`: from storage, or drawn by `render` (which returns
  `{:ok, png}`) and stored. Options:

    * `:stale` – a second key where the last good picture of this surface is
      kept; every fresh render is written there too.
    * `:deadline` – milliseconds to wait for a render before answering with
      the `:stale` picture, when there is one.
  """
  def cached(key, render, opts \\ []) when is_binary(key) and is_function(render, 0) do
    case ShareCard.cache_get(key) do
      {:ok, png} -> {:ok, png}
      :miss -> fly(key, render, opts)
    end
  end

  defp fly(key, render, opts) do
    job = fn ->
      with {:ok, png} <- render.() do
        ShareCard.cache_put(key, png)
        if is_binary(opts[:stale]), do: ShareCard.cache_put(opts[:stale], png)
        {:ok, png}
      end
    end

    case Process.whereis(__MODULE__) do
      nil ->
        job.()

      _pid ->
        deadline = opts[:deadline]
        stale = opts[:stale]

        try do
          GenServer.call(__MODULE__, {:run, key, job}, if(is_integer(deadline) and is_binary(stale), do: deadline, else: @call_timeout))
        catch
          :exit, {:timeout, _} ->
            case is_binary(stale) && ShareCard.cache_get(stale) do
              {:ok, png} ->
                Autogenesis.Funnel.track("share_art_stale_served", %{props: %{"surface" => surface(key)}})
                {:ok, png}

              _ ->
                # No older picture: wait for this one after all.
                try do
                  GenServer.call(__MODULE__, {:run, key, job}, @call_timeout)
                catch
                  :exit, _ -> {:error, :render_timeout}
                end
            end

          :exit, _ ->
            {:error, :render_unavailable}
        end
    end
  end

  @doc "Draw `key` in the background if it is not stored yet (for warming)."
  def warm(key, render, opts \\ []) when is_binary(key) and is_function(render, 0) do
    case ShareCard.cache_get(key) do
      {:ok, _} -> :hit
      :miss -> fly(key, render, opts) |> elem(0)
    end
  end

  # How long after the ask the pictures are drawn (a burst of edits is drawn
  # once, at the end), and how long an event is then left alone.
  @warm_delay_ms 20_000
  @warm_quiet_ms 10 * 60 * 1000

  @doc """
  Draw this event's link preview and story poster soon, in the background –
  when a host opens their event (the moment before a share, and a new day's
  countdown) and when what the pictures show changes (a Save, a new cover).
  At most once per event per ten minutes on this server; free to call often.
  Off in test (`config :autogenesis, Autogenesis.ShareArt, warm: false`).
  """
  def warm_later(build_id) when is_integer(build_id) do
    if Application.get_env(:autogenesis, __MODULE__, []) |> Keyword.get(:warm, true) do
      GenServer.cast(__MODULE__, {:warm_later, build_id})
    end

    :ok
  catch
    _, _ -> :ok
  end

  def warm_later(_), do: :ok

  defp surface("share-cards/" <> _), do: "card"
  defp surface("share-posters/" <> _), do: "poster"
  defp surface(_), do: "other"

  # ── server ───────────────────────────────────────────────────────────────

  @impl true
  def init(:ok), do: {:ok, %{running: %{}, waiting: %{}, refs: %{}, queue: :queue.new(), warming: MapSet.new()}}

  @impl true
  def handle_cast({:warm_later, id}, state) do
    recent? = match?({:ok, _}, Autogenesis.BoundedCache.get(:share_art_warmed, id))

    if recent? or MapSet.member?(state.warming, id) do
      {:noreply, state}
    else
      Process.send_after(self(), {:warm, id}, @warm_delay_ms)
      {:noreply, %{state | warming: MapSet.put(state.warming, id)}}
    end
  end

  @impl true
  def handle_call({:run, key, job}, from, state) do
    cond do
      Map.has_key?(state.waiting, key) ->
        Autogenesis.Funnel.track("share_art_joined", %{props: %{"surface" => surface(key)}})
        {:noreply, update_in(state.waiting[key], &[from | &1])}

      map_size(state.running) < @max_running ->
        {:noreply, start(state, key, job, [from])}

      true ->
        {:noreply, %{state | waiting: Map.put(state.waiting, key, [from]), queue: :queue.in({key, job}, state.queue)}}
    end
  end

  @impl true
  def handle_info({ref, result}, state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    Logger.warning("ShareArt render crashed: #{inspect(reason)}")
    {:noreply, finish(state, ref, {:error, :render_crashed})}
  end

  def handle_info({:warm, id}, state) do
    Autogenesis.BoundedCache.put(:share_art_warmed, id, true, @warm_quiet_ms, 20_000)
    Task.Supervisor.start_child(Autogenesis.ShareArt.Tasks, fn -> warm_now(id) end)
    {:noreply, %{state | warming: MapSet.delete(state.warming, id)}}
  end

  def handle_info(_, state), do: {:noreply, state}

  # The drawing itself runs in its own task, so it can take a render slot
  # through `cached/3` like any request (this server must not call itself).
  defp warm_now(id) do
    case Autogenesis.Sandbox.get_build(id) do
      nil ->
        :ok

      build ->
        card = Autogenesis.ShareCard.warm(build)
        poster = Autogenesis.SharePoster.warm(build)
        Autogenesis.Funnel.track("share_art_warmed", %{build_id: id, props: %{"card" => to_string(card), "poster" => to_string(poster)}})
    end
  rescue
    e -> Logger.warning("ShareArt warm failed for build #{id}: #{Exception.message(e)}")
  end

  defp start(state, key, job, froms) do
    # Not linked: a render that dies must not take the queue down with it.
    %Task{ref: ref} = Task.Supervisor.async_nolink(Autogenesis.ShareArt.Tasks, fn -> safe(job) end)

    %{
      state
      | running: Map.put(state.running, key, ref),
        refs: Map.put(state.refs, ref, key),
        waiting: Map.update(state.waiting, key, froms, &(&1 ++ froms))
    }
  end

  defp finish(state, ref, result) do
    case Map.pop(state.refs, ref) do
      {nil, _} ->
        state

      {key, refs} ->
        {froms, waiting} = Map.pop(state.waiting, key, [])
        Enum.each(froms, &GenServer.reply(&1, result))
        next(%{state | refs: refs, waiting: waiting, running: Map.delete(state.running, key)})
    end
  end

  defp next(state) do
    if map_size(state.running) < @max_running do
      case :queue.out(state.queue) do
        {{:value, {key, job}}, queue} -> start(%{state | queue: queue}, key, job, [])
        {:empty, _} -> state
      end
    else
      state
    end
  end

  defp safe(job) do
    job.()
  rescue
    e -> {:error, {:render_crashed, Exception.message(e)}}
  end
end
