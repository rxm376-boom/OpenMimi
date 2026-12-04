defmodule Autogenesis.QuestionsTest do
  @moduledoc """
  FACTS-HANDOFF §3 — a question asked on the PAGE reaches the manager.

  `QABox` is the component whose whole purpose is letting a guest ask the host
  something, 17 templates ship one, and not one of them reached
  `Watchers.questions/3` — the watcher that can answer "what time does it
  start?" from the event's own declared details. `open_questions` came only
  from the chat.

  What is pinned here: the two readers of "which collections are Q&A boxes"
  are ONE function, the ANSWERED rule matches the renderer's (a guest sees
  only answered rows, so a desk that disagreed would chase a question everyone
  can already read), the desk words differ by where the question came from,
  the answer goes back to the page rather than the chat, and NO ASKER EVER
  APPEARS — `qa_submit` stores no name and scrubs `created_by` from egress, so
  a page question is anonymous end to end.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Questions, Watchers}

  @renderer Path.expand("../../../autogenesis_frontend/lib/renderer/ast_renderer.dart", __DIR__)
  @care Path.expand("../../lib/autogenesis/care.ex", __DIR__)

  defp box(extra \\ %{}) do
    %{
      "initial_screen" => "home",
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [Map.merge(%{"type" => "QABox"}, extra)]
        }
      }
    }
  end

  defp build(opts \\ []) do
    %{
      id: 1,
      owner_id: 7,
      title: "Housewarming",
      start_time: Keyword.get(opts, :start_time, "19:00"),
      end_time: nil,
      location: %{"name" => "The flat"}
    }
  end

  describe "which collections are Q&A boxes" do
    test "the declared name, and the default when none is declared" do
      assert Questions.collections(box(%{"collection" => "asks_for_host"})) == ["asks_for_host"]
      assert Questions.collections(box()) == ["questions"]
    end

    test "a page with no QABox has none, and rubbish is not a crash" do
      assert Questions.collections(%{"screens" => %{}}) == []
      assert Questions.collections(nil) == []
      assert Questions.collections("nope") == []
    end

    test "every box on the page, deduplicated" do
      ast = %{
        "screens" => %{
          "a" => %{"type" => "Page", "children" => [%{"type" => "QABox", "collection" => "q1"}]},
          "b" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "QABox", "collection" => "q2"},
              %{"type" => "QABox", "collection" => "q1"}
            ]
          }
        }
      }

      assert Enum.sort(Questions.collections(ast)) == ["q1", "q2"]
    end

    test "the channel's allowlist is this same function, not a second walk" do
      # Two walks would be two answers to one question, and both failure
      # directions are silent: a question the host can never be told about, or
      # a read of rows no box owns.
      channel =
        Path.expand("../../lib/autogenesis_web/channels/build_channel.ex", __DIR__) |> Autogenesis.SourceText.read!()

      assert channel =~ "defp qa_collections(ast), do: Autogenesis.Questions.collections(ast)"
    end
  end

  describe "answered" do
    test "the flag, or any text in the answer" do
      assert Questions.answered?(%{"answered" => true})
      assert Questions.answered?(%{"answer" => "Yes, there's parking."})
      refute Questions.answered?(%{"answered" => false, "answer" => ""})
      refute Questions.answered?(%{"answer" => "   "})
      refute Questions.answered?(%{})
      refute Questions.answered?(nil)
    end

    test "and it is the RENDERER's rule, mirrored" do
      # The box shows a guest only the answered rows. If these two ever
      # disagree the desk chases a question every guest can already read, or
      # goes quiet on one nobody can see.
      src = Autogenesis.SourceText.read!(@renderer)

      assert src =~
               "r['answered'] == true || '${r['answer'] ?? ''}'.trim().isNotEmpty",
             "the renderer's answeredRow rule moved — Questions.answered?/1 has to move with it"
    end
  end

  describe "the desk row" do
    test "a PAGE question names no asker and says where it is" do
      q = %{id: "row-1", collection: "questions", body: "Is there parking?", source: :page, at: ""}
      row = Watchers.questions(%{open_questions: [q]}, build(), ~D[2026-09-11])

      assert row.title == "A question on your page is waiting on you"
      assert row.detail == "“Is there parking?”"
      refute row.detail =~ "Someone:"
      assert row.id == "questions:page:row-1"
    end

    test "a CHAT question still names who asked" do
      q = %{id: 9, from: "Ana", body: "Can I bring my dog?", source: :chat}
      row = Watchers.questions(%{open_questions: [q]}, build(), ~D[2026-09-11])

      assert row.title == "A question in the chat is waiting on you"
      assert row.detail == "Ana: “Can I bring my dog?”"
      assert row.proposal.kind == :chat
    end

    test "a row with no source at all reads as chat, which is what every caller before this one meant" do
      row = Watchers.questions(%{open_questions: [%{id: 9, from: "Ana", body: "when?"}]}, build(), ~D[2026-09-11])
      assert row.id == "questions:chat:9"
    end

    test "several from both places is one row, and it does not claim they are all in the chat" do
      qs = [
        %{id: "r1", collection: "questions", body: "Parking?", source: :page, at: ""},
        %{id: 9, from: "Ana", body: "Dogs?", source: :chat}
      ]

      row = Watchers.questions(%{open_questions: qs}, build(), ~D[2026-09-11])
      assert row.title == "2 questions are waiting on you"
    end
  end

  describe "the answer goes back where the question was asked" do
    test "a page question Mimi can answer becomes an answer ON THE PAGE" do
      q = %{id: "row-1", collection: "questions", body: "what time does it start?", source: :page, at: ""}

      row =
        Watchers.questions(
          %{open_questions: [q], answer_matches: %{"page:row-1" => "It's on Sun, Sep 6, at 7 PM."}},
          build(),
          ~D[2026-09-11]
        )

      assert %{kind: :act, verb: "answer_question", args: args, voice: :mimi} = row.proposal
      assert args["collection"] == "questions"
      assert args["id"] == "row-1"
      assert args["text"] =~ "Mimi here"
      # NOT the chat: the box would still read "no questions yet" to every guest.
      refute row.proposal.verb == "post_chat"
    end

    test "a chat question handed to the watcher is still answered in the chat" do
      # The brief no longer hands the watcher chat questions (owner, Sep 21
      # 2026: they left the desk) – Mimi answers those in the chat itself,
      # from the saved answers. The shape holds for any caller that does.
      q = %{id: 9, from: "Ana", body: "what time does it start?", source: :chat}

      row =
        Watchers.questions(
          %{open_questions: [q], answer_matches: %{"chat:9" => "It's on Sun, Sep 6, at 7 PM."}},
          build(),
          ~D[2026-09-11]
        )

      assert %{kind: :act, verb: "post_chat"} = row.proposal
    end

    test "a page question nothing can answer is still an act — it carries the row and no words" do
      q = %{id: "row-9", collection: "questions", body: "Can I bring my dog?", source: :page, at: ""}
      row = Watchers.questions(%{open_questions: [q]}, build(), ~D[2026-09-11])

      assert %{kind: :act, verb: "answer_question", args: args, draft: nil, voice: :host} = row.proposal
      # The question rides along so "Save as an answer" saves what was asked.
      assert args == %{"collection" => "questions", "id" => "row-9", "question" => "Can I bring my dog?"}
      refute Map.has_key?(args, "text")
    end

    test "and Care will not run that one by itself, because there are no words to run" do
      # A verb that speaks needs words. Without the guard the sweep would call
      # the verb with no text every night, fail, and bring the concern back
      # tomorrow — a silent retry loop around a question only a person can
      # answer.
      src = Autogenesis.SourceText.read!(@care)

      assert src =~ ~s|defp handled_by_mimi?(%{proposal: %{kind: :act, verb: "answer_question", args: args}}, _settings)|
      assert src =~ "when not is_map_key(args, \"text\")"
    end
  end

  describe "the verb" do
    test "answer_question is auto-eligible, exactly like the post_chat it sits beside" do
      # Same family, same drafted words, same audience — the only difference is
      # which surface the asker is watching. A host who handed Mimi one and not
      # the other would be drawing a line the guest cannot see.
      assert Autogenesis.Manager.auto_eligible?("answer_question")
      assert "questions" in Autogenesis.Manager.act_families()
      refute Autogenesis.Manager.owner_only?("answer_question")
    end

    test "it refuses a collection that is not a Q&A box on this page" do
      b = %Autogenesis.Sandbox.Build{id: 1, owner_id: 7, raw_code: Jason.encode!(box())}
      assert Questions.answer(b, "not_a_box", "row-1", "Yes") == {:error, :unknown_collection}
    end

    test "and it refuses an empty answer rather than marking a row answered with nothing in it" do
      b = %Autogenesis.Sandbox.Build{id: 1, owner_id: 7, raw_code: Jason.encode!(box())}
      assert Questions.answer(b, "questions", "row-1", "   ") == {:error, :empty}
    end
  end
end
