defmodule Autogenesis.Stickers do
  @moduledoc """
  THE STICKERS AN EVENT IS OFFERED, served with it (Journey 21: a
  Friendsgiving had the same 36 stickers as everything else, and no 🦃 🥧 🍂
  🍁, because the set was a constant in the app).

  Three groups, in this order, each with the host's words for it:

    * "For this event" – by the occasion its words name (`Season.occasion/1`).
    * the month it happens in ("November") – by `Season.month/1`.
    * "Everyday" – the old set, which the app keeps as its own copy for when
      this answer has not arrived (`kEventEmoji`, `decor.dart`).

  A sticker is any one emoji (`Autogenesis.Decor` checks the value, not a
  list), so a new set here is drawn by every app without a release.
  """

  # The app's everyday set, in its order (`kEventEmoji`). Keep the two equal.
  @everyday ~w(🎉 🎂 🎈 🥳 ✨ ⭐ ❤️ 🔥 🌸 🌈 🍕 🌮 🍻 🥂 ☕ 🍓 🎃 🎄 ❄️ ☀️ 🌙 ⚽ 🏀 🎸 🎧 🎮 📚 🎨 📷 ✈️ 🌊 🏔️ 🐶 🐱 🦋 🌻)

  @by_occasion %{
    "thanksgiving" => ~w(🦃 🥧 🍂 🍁 🌽 🍠 🍗 🥖 🧡 🙏),
    "halloween" => ~w(🎃 👻 🦇 🕷️ 🕸️ 🍬 🍭 🧙 💀 🌕),
    "christmas" => ~w(🎄 🎅 🎁 ⛄ 🦌 🕯️ 🔔 🧦 🍪 ❄️),
    "new_year" => ~w(🥂 🎆 🎇 🍾 🕛 ✨ 🎊 🪩),
    "valentines" => ~w(💘 💝 💌 🌹 🍫 💕 💋 🥰),
    "birthday" => ~w(🎂 🎈 🎁 🥳 🕯️ 🎊 🧁 🎉),
    "wedding" => ~w(💍 💐 🥂 💒 🤍 🕊️ 💌 🌿),
    "baby" => ~w(🍼 👶 🧸 🎀 🐣 🌼 🩷 🩵),
    "graduation" => ~w(🎓 📜 🎉 🏆 📚 ✏️ 🥳),
    "pride" => ~w(🏳️‍🌈 🌈 💖 ✊ 🦄 💜),
    "beach" => ~w(🌊 🐚 🏖️ 🦀 ♻️ 🐢 🧤 🪣 🌞),
    "volunteer" => ~w(🤝 💚 ♻️ 🧤 🌱 🙌 📦),
    "potluck" => ~w(🍲 🥗 🥧 🍽️ 🥘 🧀 🥖 🍝),
    "picnic" => ~w(🧺 🍉 🌭 🍔 🔥 🌳 🧃 🥪),
    "dinner" => ~w(🍽️ 🍷 🥂 🔥 🍴 🦪 🥩 🍮 🌿),
    "drinks" => ~w(🍸 🍹 🍷 🍻 🥂 🍋 🧊 🪩),
    "games" => ~w(🎲 🃏 🎮 🏆 ♟️ 🧩 🎯),
    "books" => ~w(📚 📖 ☕ 🔖 🖋️ 🕯️),
    "music" => ~w(🎸 🎤 🎶 🎧 🥁 🎹 🪩),
    "sports" => ~w(⚽ 🏀 🏃 🏅 🏆 👟 🥇)
  }

  @by_month %{
    1 => ~w(❄️ ☃️ 🧣 🧤 ☕ 🥂),
    2 => ~w(💘 💝 🌹 ❄️ 🍫 ☕),
    3 => ~w(🌷 🌱 🍀 🌼 🐣 ☔),
    4 => ~w(🌷 🐇 🐣 🌸 🌼 ☔),
    5 => ~w(🌸 🌼 🌞 🍓 🦋 🌿),
    6 => ~w(🌞 🍓 🌻 🍦 🦋 🏳️‍🌈),
    7 => ~w(☀️ 🏖️ 🍉 🍦 🌊 🎆),
    8 => ~w(☀️ 🏖️ 🍉 🍦 🌊 🕶️),
    9 => ~w(🍎 🍂 📚 ✏️ 🌾 ☕),
    10 => ~w(🎃 🍂 🍁 👻 🍎 🌕),
    11 => ~w(🍂 🍁 🦃 🥧 🧣 ☕),
    12 => ~w(🎄 ❄️ ⛄ 🎁 ✨ 🕯️)
  }

  @months ~w(January February March April May June July August September October November December)

  @doc """
  The groups for this event: `[%{"key", "label", "stickers"}]`, the
  occasion's first. A sticker shown in an earlier group is not repeated.
  """
  def groups(build, today \\ Date.utc_today()) do
    month = Autogenesis.Season.month(build, today)
    occasion = Autogenesis.Season.occasion(build)

    [
      occasion && %{"key" => "occasion", "label" => "For this event", "stickers" => Map.get(@by_occasion, occasion, [])},
      %{"key" => "season", "label" => Enum.at(@months, month - 1), "stickers" => Map.fetch!(@by_month, month)},
      %{"key" => "everyday", "label" => "Everyday", "stickers" => @everyday}
    ]
    |> Enum.reject(&(is_nil(&1) or &1["stickers"] == []))
    |> dedupe()
  end

  @doc "The everyday set (the app's own copy must match)."
  def everyday, do: @everyday

  @doc "Every sticker any group can offer – each must pass `Autogenesis.Decor`."
  def all, do: Enum.uniq(@everyday ++ Enum.flat_map(Map.values(@by_occasion), & &1) ++ Enum.flat_map(Map.values(@by_month), & &1))

  defp dedupe(groups) do
    {out, _} =
      Enum.map_reduce(groups, MapSet.new(), fn g, seen ->
        fresh = Enum.reject(g["stickers"], &MapSet.member?(seen, &1))
        {Map.put(g, "stickers", fresh), Enum.into(fresh, seen)}
      end)

    Enum.reject(out, &(&1["stickers"] == []))
  end
end
