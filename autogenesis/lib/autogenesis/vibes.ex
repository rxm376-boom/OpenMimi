defmodule Autogenesis.Vibes do
  @moduledoc """
  The VIBE PRESET REGISTRY — the single source of truth for app aesthetics.

  Aesthetics are the PLATFORM's job, not the generator's. The model emits one
  top-level token — `"vibe": "<id>"` — and `expand_ast/1` (run inside
  `AstRepair.repair_all`) swaps it for the preset's complete `theme`. Owners
  then have FULL per-token freedom in Edit Mode; the preset is only the
  starting position.

  Why: composing 8 correlated theme fields coherently is a judgment task a fast
  generator reliably flubs (observed: every build collapsing to
  geometric/slate/clean). Picking one label from a described menu is a
  recognition task it does well. The menu the model sees is GENERATED from this
  registry (`menu_block/0`), so presets and prompt can never drift apart.

  Every theme value here must stay inside ThemeTokenValidator's vocabularies
  (which mirror design_tokens.dart) — presets are valid by construction.
  """

  @default_id "clean-slate"

  # id → %{blurb, domains (menu copy), tags (nearest/1 matching), theme}.
  # Order matters only for menu presentation; grouped loosely by family.
  @presets [
    # ---- clean / utility ----------------------------------------------------
    %{
      id: "clean-slate",
      blurb: "quiet indigo utility; subtle depth, content-first",
      domains: "dashboards, admin tools, plain utilities",
      tags: ~w(clean simple utility admin dashboard tool neutral),
      theme: %{
        "accent" => "#4F46E5",
        "accent2" => "#06B6D4",
        "mode" => "light",
        "font" => "geometric",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "slate",
        "style" => "clean"
      }
    },
    %{
      id: "soft-slate",
      blurb: "quiet indigo utility with lifted, soft-shadowed cards",
      domains: "dashboards, CRMs, admin tools that want depth over flatness",
      tags: ~w(clean soft elevated card shadow lifted dashboard crm admin utility neutral),
      theme: %{
        "accent" => "#4F46E5",
        "accent2" => "#06B6D4",
        "mode" => "light",
        "font" => "geometric",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "slate",
        "style" => "soft"
      }
    },
    %{
      id: "citrus-startup",
      blurb: "sunny orange energy on warm cream; friendly product feel",
      domains: "consumer apps, productivity with personality, small business",
      tags: ~w(startup orange citrus fresh energetic product consumer business),
      theme: %{
        "accent" => "#EA580C",
        "accent2" => "#FACC15",
        "mode" => "light",
        "font" => "geometric",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "warm",
        "style" => "clean"
      }
    },
    %{
      id: "clinic-fresh",
      blurb: "calm teal-and-green clarity; trustworthy and airy",
      domains: "health, fitness, habits, medical, self-care",
      tags: ~w(health medical clinic fitness habit wellness doctor clean fresh),
      theme: %{
        "accent" => "#0891B2",
        "accent2" => "#22C55E",
        "mode" => "light",
        "font" => "geometric",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "paper",
        "style" => "minimal"
      }
    },
    %{
      id: "graphite-pro",
      blurb: "cool precision sans, dense and quiet; numbers lead",
      domains: "analytics, engineering, ops consoles, finance tooling",
      tags: ~w(analytics data engineering ops metrics pro graphite precise dense),
      theme: %{
        "accent" => "#0EA5E9",
        "accent2" => "#64748B",
        "mode" => "light",
        "font" => "technical",
        "density" => "compact",
        "radius" => "rounded",
        "surface" => "slate",
        "style" => "minimal"
      }
    },

    # ---- editorial / classic ------------------------------------------------
    %{
      id: "paper-press",
      blurb: "big serif headlines, hairline rules, oxblood on off-white",
      domains: "news, magazines, blogs, essays, recipes",
      tags: ~w(news editorial magazine press blog essay article journal recipe),
      theme: %{
        "accent" => "#9F1239",
        "accent2" => "#1E40AF",
        "mode" => "light",
        "font" => "editorial",
        "density" => "comfortable",
        "radius" => "sharp",
        "surface" => "paper",
        "style" => "clean"
      }
    },
    %{
      id: "bankers-classic",
      blurb: "navy and bronze restraint; transitional serif authority",
      domains: "finance, legal, government, formal records",
      tags: ~w(finance legal bank money gov government formal official classic),
      theme: %{
        "accent" => "#1E3A8A",
        "accent2" => "#B45309",
        "mode" => "light",
        "font" => "classic",
        "density" => "compact",
        "radius" => "sharp",
        "surface" => "paper",
        "style" => "clean"
      }
    },
    %{
      id: "varsity-crest",
      blurb: "maroon and gold school spirit; collegiate and proud",
      domains: "schools, clubs, teams, alumni, academia",
      tags: ~w(school club team varsity college academy university crest alumni),
      theme: %{
        "accent" => "#7F1D1D",
        "accent2" => "#D97706",
        "mode" => "light",
        "font" => "classic",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "paper",
        "style" => "clean"
      }
    },
    %{
      id: "royal-editorial",
      blurb: "violet ink and modern serif; cultured, a little theatrical",
      domains: "arts, culture, theatre, books, long-form writing",
      tags: ~w(arts culture theatre books writing royal violet literary museum),
      theme: %{
        "accent" => "#6D28D9",
        "accent2" => "#C026D3",
        "mode" => "light",
        "font" => "elegant",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "paper",
        "style" => "clean"
      }
    },

    # ---- warm / organic -----------------------------------------------------
    %{
      id: "warm-journal",
      blurb: "amber and blush on cream; soft, personal, hand-kept",
      domains: "journals, diaries, family, memories, gratitude",
      tags: ~w(journal diary family memory personal warm cozy gratitude scrapbook),
      theme: %{
        "accent" => "#B45309",
        "accent2" => "#DB2777",
        "mode" => "light",
        "font" => "humanist",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "warm",
        "style" => "soft"
      }
    },
    %{
      id: "sage-garden",
      blurb: "greens on paper, pill-round and unhurried",
      domains: "plants, gardening, sustainability, mindfulness, slow living",
      tags: ~w(plant garden green nature sustainability eco mindful calm sage),
      theme: %{
        "accent" => "#15803D",
        "accent2" => "#84CC16",
        "mode" => "light",
        "font" => "humanist",
        "density" => "spacious",
        "radius" => "pill",
        "surface" => "paper",
        "style" => "soft"
      }
    },
    %{
      id: "forest-lodge",
      blurb: "deep pine and copper; rustic, grounded, outdoorsy",
      domains: "outdoors, hiking, cabins, food & drink, hunting/fishing",
      tags: ~w(outdoor hike forest cabin lodge camp rustic fishing hunting bbq),
      theme: %{
        "accent" => "#166534",
        "accent2" => "#B45309",
        "mode" => "light",
        "font" => "refined",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "warm",
        "style" => "premium"
      }
    },
    %{
      id: "coastal-air",
      blurb: "sea teal and sand, spacious and breezy",
      domains: "travel, vacations, boats, beach towns, itineraries",
      tags: ~w(travel vacation beach coast sea ocean boat trip itinerary summer),
      theme: %{
        "accent" => "#0E7490",
        "accent2" => "#F59E0B",
        "mode" => "light",
        "font" => "refined",
        "density" => "spacious",
        "radius" => "soft",
        "surface" => "warm",
        "style" => "minimal"
      }
    },
    %{
      id: "retro-diner",
      blurb: "cherry red and mint, chunky and cheerful",
      domains: "food, recipes, cafés, quirky shops, game nights",
      tags: ~w(food recipe diner cafe restaurant retro kitchen cooking menu quirky),
      theme: %{
        "accent" => "#DC2626",
        "accent2" => "#0D9488",
        "mode" => "light",
        "font" => "playful",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "warm",
        "style" => "brutalist"
      }
    },

    # ---- social / playful ---------------------------------------------------
    %{
      id: "bubblegum-pop",
      blurb: "pink and purple, max-round, unapologetically fun",
      domains: "kids, parties, friend groups, casual games",
      tags: ~w(kids fun party pink cute playful bubbly casual friends birthday),
      theme: %{
        "accent" => "#EC4899",
        "accent2" => "#8B5CF6",
        "mode" => "light",
        "font" => "playful",
        "density" => "comfortable",
        "radius" => "pill",
        "surface" => "warm",
        "style" => "soft"
      }
    },
    %{
      id: "sunset-social",
      blurb: "warm orange-to-rose glow; lively and social",
      domains: "social feeds, communities, dating, events with friends",
      tags: ~w(social community feed dating event meetup sunset friends share),
      theme: %{
        "accent" => "#F97316",
        "accent2" => "#E11D48",
        "mode" => "light",
        "font" => "humanist",
        "density" => "comfortable",
        "radius" => "pill",
        "surface" => "warm",
        "style" => "soft"
      }
    },

    # ---- bold / dark --------------------------------------------------------
    %{
      id: "neon-arcade",
      blurb: "hot magenta and cyan on near-black; electric, game-on",
      domains: "games, leaderboards, tournaments, nightlife, hype",
      tags: ~w(game arcade neon gaming leaderboard tournament esports night hype),
      theme: %{
        "accent" => "#F0338D",
        "accent2" => "#22D3EE",
        "mode" => "dark",
        "font" => "bold",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "ink",
        "style" => "premium"
      }
    },
    %{
      id: "stadium-bold",
      blurb: "heavy condensed display, big scores, broadcast energy",
      domains: "sports, fantasy leagues, matchdays, competitions",
      tags: ~w(sports stadium team score league match fantasy competition bold),
      theme: %{
        "accent" => "#1D4ED8",
        "accent2" => "#F97316",
        "mode" => "light",
        "font" => "bold",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "slate",
        "style" => "clean"
      }
    },
    %{
      id: "brutalist-zine",
      blurb: "hard shadows, heavy borders, red-and-yellow shout",
      domains: "indie projects, zines, punk shows, DIY gigs",
      tags: ~w(brutalist zine punk diy indie raw loud bold poster underground),
      theme: %{
        "accent" => "#EF2D24",
        "accent2" => "#FFD60A",
        "mode" => "light",
        "font" => "bold",
        "density" => "comfortable",
        "radius" => "sharp",
        "surface" => "paper",
        "style" => "brutalist"
      }
    },
    %{
      id: "midnight-terminal",
      blurb: "phosphor cyan on ink, monospace, gridline calm",
      domains: "dev tools, logs, crypto, data feeds, home labs",
      tags: ~w(terminal dev code hacker crypto log data console matrix dark),
      theme: %{
        "accent" => "#22D3EE",
        "accent2" => "#A3E635",
        "mode" => "dark",
        "font" => "mono",
        "density" => "compact",
        "radius" => "rounded",
        "surface" => "ink",
        "style" => "terminal"
      }
    },
    %{
      id: "cosmic-dark",
      blurb: "violet-and-cyan glow on deep space; sleek and futurist",
      domains: "space, science, tech showcases, night-mode-first apps",
      tags: ~w(space cosmic science future astronomy stars galaxy dark sleek),
      theme: %{
        "accent" => "#7C3AED",
        "accent2" => "#06B6D4",
        "mode" => "dark",
        "font" => "geometric",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "ink",
        "style" => "premium"
      }
    },

    # ---- luxe / gallery -----------------------------------------------------
    %{
      id: "luxe-noir",
      blurb: "champagne gold on black, high-contrast serif drama",
      domains: "luxury, fashion, hospitality, weddings, fine dining",
      tags: ~w(luxury fashion gold wedding hotel elegant premium noir fine vip),
      theme: %{
        "accent" => "#D4AF37",
        "accent2" => "#F5E1C0",
        "mode" => "dark",
        "font" => "elegant",
        "density" => "spacious",
        "radius" => "sharp",
        "surface" => "ink",
        "style" => "premium"
      }
    },
    %{
      id: "gallery-white",
      blurb: "near-black on white, invisible chrome; the work is the color",
      domains: "portfolios, photography, art, minimal showcases",
      tags: ~w(portfolio photography art gallery minimal white showcase studio),
      theme: %{
        "accent" => "#18181B",
        "accent2" => "#A1A1AA",
        "mode" => "light",
        "font" => "refined",
        "density" => "spacious",
        "radius" => "sharp",
        "surface" => "paper",
        "style" => "minimal"
      }
    },

    # ---- for the occasion (Journeys 17 and 21, Oct 2 2026) ----------------
    # Looks for EVENTS, not apps: each names the occasions it suits
    # (`Autogenesis.Season.occasion/1`) and the months it belongs to, so the
    # strip leads with a harvest look for a Friendsgiving in November and a
    # supper club for a restaurant (`for_event/1`). The older looks stay –
    # every one still expands, snaps and is offered – after these.
    %{
      id: "harvest-table",
      name: "Harvest table",
      blurb: "rust and mustard on cream, a warm serif; autumn round a long table",
      domains: "thanksgiving, friendsgiving, harvest suppers, autumn dinners",
      tags: ~w(thanksgiving friendsgiving harvest autumn fall turkey potluck dinner cozy),
      occasions: ~w(thanksgiving potluck),
      months: [9, 10, 11],
      theme: %{
        "accent" => "#B4532A",
        "accent2" => "#C98A1B",
        "mode" => "light",
        "font" => "classic",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "warm",
        "style" => "soft"
      }
    },
    %{
      id: "supper-club",
      name: "Supper club",
      blurb: "ember orange and old gold on near-black; candlelit and grown-up",
      domains: "restaurants, supper clubs, tasting menus, opening nights, wine dinners",
      tags: ~w(restaurant supper dinner tasting chef kitchen grill wine opening candlelit),
      occasions: ~w(dinner drinks),
      months: [],
      theme: %{
        "accent" => "#EA580C",
        "accent2" => "#CA8A04",
        "mode" => "dark",
        "font" => "editorial",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "ink",
        "style" => "premium"
      }
    },
    %{
      id: "spooky-night",
      name: "Spooky night",
      blurb: "pumpkin orange and violet on black; a little haunted",
      domains: "halloween parties, costume nights, haunted houses",
      tags: ~w(halloween spooky costume haunted pumpkin witch night party),
      occasions: ~w(halloween),
      months: [10],
      theme: %{
        "accent" => "#F97316",
        "accent2" => "#8B5CF6",
        "mode" => "dark",
        "font" => "bold",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "ink",
        "style" => "premium"
      }
    },
    %{
      id: "winter-glow",
      name: "Winter glow",
      blurb: "holly red and pine on snow-white paper; festive, classic",
      domains: "holiday parties, christmas, secret santa, winter gatherings",
      tags: ~w(christmas holiday winter festive santa secret gift snow xmas),
      occasions: ~w(christmas),
      months: [12, 1],
      theme: %{
        "accent" => "#B91C1C",
        "accent2" => "#15803D",
        "mode" => "light",
        "font" => "elegant",
        "density" => "comfortable",
        "radius" => "soft",
        "surface" => "paper",
        "style" => "clean"
      }
    },
    %{
      id: "champagne",
      name: "Champagne",
      blurb: "gold on midnight, a fine serif; a toast at midnight",
      domains: "new year's eve, galas, anniversaries, engagement parties",
      tags: ~w(nye new year gala anniversary engagement toast champagne celebration elegant),
      occasions: ~w(new_year wedding),
      months: [12, 1],
      theme: %{
        "accent" => "#D4A017",
        "accent2" => "#E5E7EB",
        "mode" => "dark",
        "font" => "elegant",
        "density" => "spacious",
        "radius" => "sharp",
        "surface" => "ink",
        "style" => "premium"
      }
    },
    %{
      id: "garden-party",
      name: "Garden party",
      blurb: "rose and sage on warm white; soft, floral, daytime",
      domains: "showers, weddings, brunches, spring gatherings, garden parties",
      tags: ~w(garden spring brunch shower wedding baby bridal floral tea picnic),
      occasions: ~w(wedding baby picnic),
      months: [3, 4, 5, 6],
      theme: %{
        "accent" => "#DB2777",
        "accent2" => "#65A30D",
        "mode" => "light",
        "font" => "refined",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "warm",
        "style" => "soft"
      }
    },
    %{
      id: "beach-day",
      name: "Beach day",
      blurb: "ocean blue and sun yellow on sand; breezy and outdoors",
      domains: "beach days, cleanups, summer parties, pool and lake days",
      tags: ~w(beach summer ocean coast surf pool lake cleanup outdoors sun),
      occasions: ~w(beach volunteer),
      months: [6, 7, 8],
      theme: %{
        "accent" => "#0284C7",
        "accent2" => "#F59E0B",
        "mode" => "light",
        "font" => "playful",
        "density" => "comfortable",
        "radius" => "pill",
        "surface" => "warm",
        "style" => "soft"
      }
    },
    %{
      id: "confetti",
      name: "Confetti",
      blurb: "magenta and sunflower, round and loud; it's a party",
      domains: "birthdays, graduations, celebrations, kids' parties",
      tags: ~w(birthday bday party celebration graduation confetti kids fun),
      occasions: ~w(birthday graduation),
      months: [],
      theme: %{
        "accent" => "#DB2777",
        "accent2" => "#F59E0B",
        "mode" => "light",
        "font" => "playful",
        "density" => "comfortable",
        "radius" => "pill",
        "surface" => "paper",
        "style" => "clean"
      }
    },
    %{
      id: "game-table",
      name: "Game table",
      blurb: "teal and cherry on dark felt; bold numbers, friendly rivalry",
      domains: "game nights, trivia, tournaments, watch parties",
      tags: ~w(game games trivia poker tournament board league watch party),
      occasions: ~w(games sports),
      months: [],
      theme: %{
        "accent" => "#14B8A6",
        "accent2" => "#E11D48",
        "mode" => "dark",
        "font" => "bold",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "ink",
        "style" => "clean"
      }
    },
    %{
      id: "good-cause",
      name: "Good cause",
      blurb: "leaf green and sky on clean paper; open, plain, welcoming",
      domains: "volunteer days, fundraisers, community meetings, drives",
      tags: ~w(volunteer charity fundraiser community cleanup drive cause nonprofit),
      occasions: ~w(volunteer beach),
      months: [],
      theme: %{
        "accent" => "#16A34A",
        "accent2" => "#0EA5E9",
        "mode" => "light",
        "font" => "humanist",
        "density" => "comfortable",
        "radius" => "rounded",
        "surface" => "paper",
        "style" => "clean"
      }
    }
  ]

  @by_id Map.new(@presets, &{&1.id, &1})

  # A HOST'S NAME FOR EVERY LOOK (Journey 19: the strip read "bankers
  # classic", "graphite pro", "clinic fresh" – the app-builder ids). The
  # occasion looks carry their own `name`; these are the older ones, named
  # by what they look like rather than what app they were for.
  @names %{
    "clean-slate" => "Indigo",
    "soft-slate" => "Soft indigo",
    "citrus-startup" => "Citrus",
    "clinic-fresh" => "Fresh mint",
    "graphite-pro" => "Graphite",
    "paper-press" => "Broadsheet",
    "bankers-classic" => "Navy and bronze",
    "varsity-crest" => "Maroon and gold",
    "royal-editorial" => "Violet ink",
    "warm-journal" => "Journal",
    "sage-garden" => "Sage",
    "forest-lodge" => "Lodge",
    "coastal-air" => "Coastal",
    "retro-diner" => "Diner",
    "bubblegum-pop" => "Bubblegum",
    "sunset-social" => "Sunset",
    "neon-arcade" => "Neon",
    "stadium-bold" => "Stadium",
    "brutalist-zine" => "Zine",
    "midnight-terminal" => "Terminal",
    "cosmic-dark" => "Cosmic",
    "luxe-noir" => "Noir",
    "gallery-white" => "Gallery"
  }

  @doc "The name a host reads for a look."
  def name(id) do
    case Map.get(@by_id, id) do
      %{name: name} when is_binary(name) -> name
      _ -> Map.get(@names, id, id |> to_string() |> String.replace("-", " ") |> String.capitalize())
    end
  end

  @doc "The looks made for events (they name occasions), in menu order."
  def event_ids, do: for(p <- @presets, Map.has_key?(p, :occasions), do: p.id)

  @doc """
  The looks made for THIS event: those whose occasions include the one its
  words name, then those whose months include the month it happens in
  (`Autogenesis.Season`). Deterministic, no model.
  """
  def for_event(build, today \\ Date.utc_today()) do
    occasion = Autogenesis.Season.occasion(build)
    month = Autogenesis.Season.month(build, today)
    eventy = Enum.filter(@presets, &Map.has_key?(&1, :occasions))

    by_occasion = for p <- eventy, occasion != nil, occasion in p.occasions, do: p.id
    by_month = for p <- eventy, month in p.months, do: p.id
    Enum.uniq(by_occasion ++ by_month)
  end

  # ==========================================================================
  # PUBLIC API
  # ==========================================================================

  @doc "Every preset id, menu order."
  def ids, do: Enum.map(@presets, & &1.id)

  def default_id, do: @default_id

  @doc "The full theme map for a preset id (nil for unknown – see nearest/1)."
  def expand(id) when is_binary(id) do
    case Map.get(@by_id, id) do
      %{theme: theme} -> theme
      _ -> nil
    end
  end

  def expand(_), do: nil

  @doc """
  Resolve any string to a preset id: exact id (case/separator-insensitive),
  else best tag/word overlap, else the default. Never fails — a garbled vibe
  still lands on a coherent look.
  """
  def nearest(input) when is_binary(input) do
    tokens = tokenize(input)

    cond do
      Map.has_key?(@by_id, Enum.join(tokens, "-")) ->
        Enum.join(tokens, "-")

      true ->
        @presets
        |> Enum.map(fn p -> {p.id, score(p, tokens)} end)
        |> Enum.max_by(fn {_id, s} -> s end, fn -> {@default_id, 0} end)
        |> case do
          {id, s} when s > 0 -> id
          _ -> @default_id
        end
    end
  end

  def nearest(_), do: @default_id

  @doc """
  AST-level expansion, run inside AstRepair.repair_all. One-shot: a present
  "vibe" is resolved and REPLACED by the preset's concrete "theme" (overriding
  any model-emitted theme — aesthetics are not the generator's job), then
  stripped, so the stored AST carries only "theme" and Edit Mode / the renderer
  are untouched. No vibe:
    • theme present (legacy builds, user-edited themes, evolves) → untouched.
    • neither → the default preset, so every app ships a complete theme.
  """
  def expand_ast(ast) when is_map(ast) do
    # THE PAGE'S TWO FONTS RIDE ON TOP OF THE PRESET (LLM-CALLS-PLAN E, owner
    # Sep 26 2026). A preset is the look; the heading and body fonts are the
    # model's pick for THIS event, and a preset that replaced them would undo
    # the one choice that makes the page read as the occasion.
    fonts = ast |> Map.get("theme") |> page_fonts()

    case Map.get(ast, "vibe") do
      v when is_binary(v) and v != "" ->
        id = nearest(v)
        Process.put(:gen_vibe, id)

        ast
        |> Map.delete("vibe")
        |> Map.put("theme", Map.merge(expand(id), fonts))

      _ ->
        theme = Map.get(ast, "theme")

        cond do
          # No look at all → the default preset, so every app ships themed.
          not is_map(theme) or map_size(theme) == 0 ->
            id = @default_id
            Process.put(:gen_vibe, "default:" <> id)
            ast |> Map.delete("vibe") |> Map.put("theme", expand(id))

          # FRESH BUILD (armed by ai.ex via :gen_mode): the model emitted a
          # "theme" instead of a "vibe" — off-contract. Snap it to the NEAREST
          # preset: deterministic, keeps the model's directional intent (font/
          # surface/mode votes), and idempotent across fix_code retries (a
          # preset theme re-matches itself exactly via the accent bonus).
          Process.get(:gen_mode) == :generate ->
            id = nearest_theme(theme)
            Process.put(:gen_vibe, "snap:" <> id)
            ast |> Map.delete("vibe") |> Map.put("theme", Map.merge(expand(id), fonts))

          # Evolve / edit / unknown callers: an existing theme may carry the
          # user's Edit Mode customizations — never touch it.
          true ->
            Map.delete(ast, "vibe")
        end
    end
  end

  def expand_ast(ast), do: ast

  defp page_fonts(theme) when is_map(theme), do: Map.take(theme, Autogenesis.ThemeTokenValidator.page_font_keys())
  defp page_fonts(_), do: %{}

  @doc """
  The preset id closest to an arbitrary theme map — token votes (font and
  surface weigh most, then style/mode/radius/density) plus an exact-accent
  bonus so a preset's own theme always re-selects itself. Ties break toward
  menu order; a theme matching nothing lands on the default.
  """
  def nearest_theme(theme) when is_map(theme) do
    @presets
    |> Enum.map(fn p -> {p.id, theme_score(p.theme, theme)} end)
    |> Enum.max_by(fn {_id, s} -> s end, fn -> {@default_id, 0} end)
    |> case do
      {id, s} when s > 0 -> id
      _ -> @default_id
    end
  end

  def nearest_theme(_), do: @default_id

  defp theme_score(preset_theme, theme) do
    eq = fn key -> Map.get(theme, key) == Map.get(preset_theme, key) end

    hex_eq = fn key ->
      a = theme |> Map.get(key, "") |> to_string() |> String.upcase()
      a != "" and a == Map.get(preset_theme, key)
    end

    0
    |> Kernel.+(if eq.("font"), do: 3, else: 0)
    |> Kernel.+(if eq.("surface"), do: 3, else: 0)
    |> Kernel.+(if eq.("mode"), do: 2, else: 0)
    |> Kernel.+(if eq.("style"), do: 1, else: 0)
    |> Kernel.+(if eq.("radius"), do: 1, else: 0)
    |> Kernel.+(if eq.("density"), do: 1, else: 0)
    |> Kernel.+(if hex_eq.("accent"), do: 4, else: 0)
    |> Kernel.+(if hex_eq.("accent2"), do: 2, else: 0)
  end

  @doc """
  The menu the generation prompt shows — built from this registry so prompt
  and presets can't drift. One line per vibe: id — feel (domains).

  (It could once be narrowed to a host-picked LOOK – six occasion-shaped
  families behind "Pick a look" on the create page – with a fence in
  `expand_ast/1`. The picker was removed and nothing set a look any more, so
  the families, the fence and the narrowed menu went: CLEANUP-PLAN §9 row 5.
  The unnarrowed menu below is byte-identical to what every build was shown.)
  """
  def menu_block, do: menu_lines(@presets)

  defp menu_lines(presets) do
    Enum.map_join(presets, "\n", fn p ->
      "    • \"#{p.id}\" – #{p.blurb} (#{p.domains})"
    end)
  end

  # ==========================================================================

  @doc """
  The "Looks" strip after a first build: `n` preset ids worth trying for
  THIS event, current look first, then the best domain matches (scored on
  the title/prompt against tags + domains), then one from each remaining
  family so the row always spans quiet → bold. Deterministic; no model.
  """
  def suggest(current_id, text, n \\ 6) do
    tokens = tokenize(to_string(text || ""))
    current = if is_binary(current_id) and Map.has_key?(@by_id, current_id), do: current_id

    scored =
      @presets
      |> Enum.reject(&(&1.id == current))
      |> Enum.map(fn p -> {p, score(p, tokens) + domain_score(p, tokens)} end)

    matches =
      scored
      |> Enum.filter(fn {_p, sc} -> sc > 0 end)
      |> Enum.sort_by(fn {p, sc} -> {-sc, family_index(p)} end)
      |> Enum.map(fn {p, _} -> p.id end)

    # One per family, in menu order, to fill what the matches didn't.
    families =
      @presets
      |> Enum.reject(&(&1.id == current))
      |> Enum.uniq_by(&family_index/1)
      |> Enum.map(& &1.id)

    (List.wrap(current) ++ matches ++ families)
    |> Enum.uniq()
    |> Enum.take(n)
  end

  defp domain_score(preset, tokens) do
    words = tokenize(preset.domains)
    Enum.count(tokens, &(&1 in words)) * 2
  end

  @family_of Map.new(
               Enum.with_index([
                 ~w(clean-slate soft-slate citrus-startup clinic-fresh graphite-pro),
                 ~w(paper-press bankers-classic varsity-crest royal-editorial),
                 ~w(warm-journal sage-garden forest-lodge coastal-air retro-diner),
                 ~w(bubblegum-pop sunset-social),
                 ~w(neon-arcade stadium-bold brutalist-zine midnight-terminal cosmic-dark),
                 ~w(luxe-noir gallery-white)
               ])
               |> Enum.flat_map(fn {ids, i} -> Enum.map(ids, &{&1, i}) end)
             )

  defp family_index(preset), do: Map.get(@family_of, preset.id, 99)

  defp tokenize(s) do
    s
    |> String.downcase()
    |> String.split(~r/[^a-z0-9]+/, trim: true)
  end

  defp score(preset, tokens) do
    id_words = String.split(preset.id, "-")
    vocab = MapSet.new(id_words ++ preset.tags)
    Enum.count(tokens, &MapSet.member?(vocab, &1))
  end
end
