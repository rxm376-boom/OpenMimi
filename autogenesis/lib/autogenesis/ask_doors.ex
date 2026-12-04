defmodule Autogenesis.AskDoors do
  @moduledoc """
  ONE LIST OF WHAT AN ASK CAN BE (AI-DOOR audit, owner Sep 29 2026).

  A host has two boxes that ask Mimi for things: Make it yours' Ask box and
  the desk's Ask Mimi. Before this they were two routers with two
  vocabularies – the desk knew artwork, looks, co-hosts, blasts and a dozen
  other host controls as cards; the panel's box knew only the page, so
  anything else typed into it was forced into a page edit ("invite my
  sister" became a sign-up form).

  This table is the one vocabulary. Every kind of ask has ONE door:

    * `:facts`   – the event's platform facts (FactChange / EditFacts): its
                   name, when, where, cost, spots, who can get in, its shape;
    * `:look`    – the page's theme (LookEdit), incl. a saved look and the
                   owner's brand colours;
    * `:artwork` – a new drawing (`Hosting.request_motif/3`, the artwork
                   sheet's own door);
    * `:words`   – the page's strings, rewritten (WordsEdit);
    * `:page`    – everything on the page (the edit ladder and the add queue);
    * `:desk`    – everything the desk's Ask Mimi owns as a card: people,
                   messages, alerts and automations, the other settings,
                   questions. Make it yours' box hands these to the desk in
                   one tap rather than guessing at them.

  The desk's card kinds come from `Editing.card_kinds/0`; each must be
  placed here (`ask_doors_test.exs` fails when a new card kind is not), so
  a card added to the desk is routed from the panel's box the day it
  ships. The words below are what the edit intake is TAUGHT for the desk's
  part (`desk_words/0` renders into its NOT THE PAGE section) – the table is
  read by both the prompt and the test, never prose in two places.

  MCP-PLAN's tools are this list again, from a third door.
  """

  # Desk card kind -> {door, the words intake is taught for it}. A kind whose
  # door is not :desk is the panel box's own lane (or a fact), and carries
  # no words here.
  @kinds %{
    "change" => {:facts, nil},
    "when" => {:facts, nil},
    "details" => {:facts, nil},
    "look" => {:look, nil},
    "artwork" => {:artwork, nil},
    "edit" => {:page, nil},
    "call_off" => {:desk, "calling it off or putting it back on"},
    "back_on" => {:desk, nil},
    "round_off" => {:desk, "calling off one round of a series"},
    "again" => {:desk, "running it again as a new event"},
    "cohost" => {:desk, "co-hosts"},
    "hand_over" => {:desk, "handing the event to someone else"},
    "team" => {:desk, "which team hosts it"},
    "add_guest" => {:desk, "adding someone to the guest list"},
    "guest_list" => {:desk, "the guest list as a file"},
    "admit_next" => {:desk, "letting in the next person from the waitlist"},
    "close_rsvp" => {:desk, "closing or opening answers"},
    "open_rsvp" => {:desk, nil},
    "lock_date" => {:desk, "locking in a voted date"},
    "lock_place" => {:desk, "locking in a voted place"},
    "next_round" => {:desk, "starting the next round"},
    "blast" => {:desk, "a blast to everyone"},
    "remind" => {:desk, "a reminder"},
    "chat" => {:desk, "a chat message"},
    "message" => {:desk, "the words of Mimi's own messages"},
    "rules" => {:desk, "what Mimi keeps out of the chat"},
    "automation" => {:desk, "alerts and things Mimi does on her own"},
    "zoom" => {:desk, "the event's Zoom meeting"},
    "custom_address" => {:desk, "the event's own web address"},
    "page" => {:desk, "the host's public page"},
    "brand" => {:desk, "saving colours or a logo to the host's brand"}
  }

  @doc "Every kind this table places."
  def kinds, do: Map.keys(@kinds)

  @doc "Which door a desk card kind is: :facts | :look | :artwork | :page | :desk, or nil."
  def door(kind), do: with({door, _} <- Map.get(@kinds, kind), do: door)

  @doc """
  The desk's part, as the edit intake is taught it: every kind the desk owns,
  in the host's words, plus questions and the settings no card names.
  """
  def desk_words do
    listed = for {_kind, {:desk, words}} <- Enum.sort(@kinds), is_binary(words), do: words
    Enum.join(listed ++ ["the RSVP rules and the other settings", "questions about the event"], "; ")
  end
end
