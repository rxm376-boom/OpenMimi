# Usage: MIX_ENV=dev mix run scripts/dump_prompt.exs [generate|evolve|fix ...]
#
# Writes the assembled catalog — the prompt AS THE MODEL RECEIVES IT — to
# tmp/prompt-<mode>.txt, and prints a size report.
#
# WHY THIS EXISTS. Everything about the builder's behaviour is decided by this
# string, and until now the only way to reason about it was to read the source
# that generates it and guess. That guessing produced three wrong "this isn't
# taught" conclusions in a single session (the icon names, `$generate_id` and
# the either-or map are all taught), and it is why nobody noticed when
# 1d20059 removed 39 of 42 worked component examples in June 2026.
#
# Read the output before concluding the doctrine is missing something.
#
# NOTE ON THE `fix` ROW: that is the catalog a STANDALONE repair carries. Inside
# a build, fix_code follows the lane it is repairing (`AI.fix_catalog_mode/0`)
# and sends the `generate` or `evolve` document instead — deliberately, so the
# repair READS the prefix the build already wrote rather than writing a second
# one nothing reads back.
#
# AND READ THE USER-TURN SCAFFOLD IT NOW ALSO WRITES. This script dumps the
# CACHED CATALOG — the system block — and nothing else. Six findings across two
# rounds of the doctrine test were reports that the lifecycle note, the declared
# subject model, the DECLARED DETAILS block and the TOPIC SCHEMAS block "are
# referenced and absent": every one of them rides the USER TURN, which this file
# never contained. tmp/prompt-user-turn.md now says so.
modes =
  case System.argv() do
    [] -> [:generate, :evolve, :fix]
    args -> Enum.map(args, &String.to_atom/1)
  end

File.mkdir_p!("tmp")

# TOKENS: chars/4 is the estimate this script printed for months UNDER A COLUMN
# LABELLED "~TOKENS", and it is wrong by a wide margin on this text. The first
# `[llm]` line off a real build measured the :generate prefix at 163,494 tokens
# where the dump reported 110,821 — the estimate undercounts the real tokenizer
# by ~32%, i.e. chars/4 should be about chars/2.7. That mislabelled number was
# quoted as a measurement and produced a wrong headline about prompt caching
# (cache_write / prefix came out 3.01x, "none of the three calls read the
# cache", when the true denominator makes it 2.04x and caching works).
#
# So: CHARS is the hard number, EST TOKENS is calibrated against that one real
# observation, and neither is ground truth. The only ground truth is the
# `[llm] call N ... cache_write=` line in the server log on a real generation.
# If that ratio is ever re-measured, change it HERE and nowhere else.
tok = fn bytes -> round(bytes / 2.7) end

IO.puts("")

IO.puts(
  String.pad_trailing("BLOCK", 12) <>
    String.pad_leading("CHARS", 10) <>
    String.pad_leading("EST TOKENS", 12) <> "  FILE"
)

for mode <- modes do
  text = Autogenesis.AI.__prompt_catalog__(mode)
  path = "tmp/prompt-#{mode}.txt"
  File.write!(path, text)

  IO.puts(
    String.pad_trailing(to_string(mode), 12) <>
      String.pad_leading(Integer.to_string(byte_size(text)), 10) <>
      String.pad_leading(Integer.to_string(tok.(byte_size(text))), 12) <> "  " <> path
  )
end

# THE SECOND SYSTEM BLOCK. The topic schemas and briefs are appended after the
# catalog in their own cache:false block, so for two rounds of the doctrine test
# they were invisible to every agent we fenced to these files — six findings
# came back saying TOPIC SCHEMAS is "referenced and absent". It renders from
# @available_topics with no build state, so there was never a reason to describe
# it instead of writing it.
topics = Autogenesis.AI.__prompt_topics__()
File.write!("tmp/prompt-topics.txt", topics)

IO.puts(
  String.pad_trailing("topics", 12) <>
    String.pad_leading(Integer.to_string(byte_size(topics)), 10) <>
    String.pad_leading(Integer.to_string(tok.(byte_size(topics))), 12) <>
    "  tmp/prompt-topics.txt"
)

gen = Autogenesis.AI.__prompt_catalog__(:generate)

# WHAT A REQUEST ACTUALLY SENDS. Every generation ships the catalog AND the
# topic block, so the per-mode row above has never been the size of anything
# that was sent — it was the size of one of two system blocks. (A real request
# narrows the topic block to the topics intake picked, so this total is the
# ceiling; a build with no topics pays the short "needs NO live-data topics"
# body instead.) The user turn rides on top of both — see prompt-user-turn.md.
IO.puts(
  String.pad_trailing("= generate", 12) <>
    String.pad_leading(Integer.to_string(byte_size(gen) + byte_size(topics)), 10) <>
    String.pad_leading(Integer.to_string(tok.(byte_size(gen) + byte_size(topics))), 12) <>
    "  catalog + topics, the whole system prefix"
)

IO.puts("""

  Worked examples in :generate ({"type": "..." nodes): #{length(Regex.scan(~r/\{"type":\s*"[A-Z]/, gen))}
  (prompt_inventory_test puts a FLOOR under this — raise it to just under
   this number once you have seen it, so a compression pass has to notice.)

  Section titles found in the :generate catalog:
""")

# NOTE the shape of this, it is the point of the whole script: the doctrine
# writes its section titles between ==== rulers, and `compact_doctrine/1`
# DELETES every ruler line before the prompt is sent. Looking for "====" here
# — which is what the source looks like — found nothing. What the model reads
# is not what ai.ex contains.
gen
|> String.split("\n")
|> Enum.filter(&(&1 =~ ~r/^[A-Z][A-Z0-9 &\/,'"()\.\-—]{11,}/))
|> Enum.uniq()
|> Enum.map(&("    " <> &1))
|> Enum.each(&IO.puts/1)

IO.puts("")

# ── THE USER TURN ────────────────────────────────────────────────────────────
# A DESCRIPTION, not a render: these blocks are assembled per request from live
# build state, so there is nothing to dump without a build. What matters is that
# a reader of the catalog knows they EXIST — the catalog references four of them
# by name, and an agent given only the catalog reasonably concludes the assembly
# is broken.
scaffold = """
# THE USER TURN — what rides WITH the catalog on a real request

`tmp/prompt-*.txt` is the cached system block only. Every generation also sends
a user turn, assembled in `AI.generate_with_tools/3` (`ai.ex`, the block around
the `user_prompt` interpolation). Do NOT conclude a referenced block is missing
because it is not in the catalog dump — check here first.

| block | source | when |
|---|---|---|
| the request itself | the user's own words | always |
| TODAY IS <date> | `AI.format_today/0` | always |
| USER LOCATION CONTEXT | `AI.format_user_location/1` | when the caller shared coordinates |
| DECLARED SUBJECT MODEL | `AI.subject_model_note/1` | when the create sheet declared an audience |
| the lifecycle note (incl. THE DATE / THE TARGET) | `AI.lifecycle_note/1` | when the create sheet declared a time shape |
| ==== DECLARED DETAILS ==== | `AI.details_note/1` | when the organizer typed any of start time / location / cost / capacity / RSVP deadline |
| the output envelope | the same function | always — `{"ast","note"}` on a fresh build, `{"ast","changes","note"}` on an evolve, with `note_doctrine/0` (the host's 1–3 lines) right after it. Title and icon come from INTAKE and suggestions are computed by the platform after the build, so the builder is asked for neither; the CANONICAL AST SHAPE has no title or icon key for the same reason |
| ==== TOPIC SCHEMAS FOR THIS BUILD ==== | `AI.topics_block/1` | a SECOND system block, appended after the catalog. NOW DUMPED: `tmp/prompt-topics.txt` holds it for every topic; a real request narrows it to the topics intake picked |
| two exemplar templates (`AI.exemplar_count/0`) | intake's `exemplar_slugs` | always — and the reason a doctrine-only test is strictly harder than production |

## Using this for a doctrine test

Fence the agent to `tmp/prompt-generate.txt`, `tmp/prompt-topics.txt` AND this
file. Everything else above is
supplied at generation time; a finding that one of them is absent is a finding
about the dump, not about the platform.
"""

File.write!("tmp/prompt-user-turn.md", scaffold)
IO.puts("  Wrote tmp/prompt-user-turn.md (what rides WITH the catalog — read it before")
IO.puts("  reporting that a referenced block is missing).")
IO.puts("")
