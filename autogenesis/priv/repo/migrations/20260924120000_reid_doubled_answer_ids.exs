defmodule Autogenesis.Repo.Migrations.ReidDoubledAnswerIds do
  @moduledoc """
  ONE ANSWER, ONE ID (UX-AUDIT-11 H3, Sep 24 2026).

  A host's saved answers took their ids from `System.unique_integer/1`, which
  starts again at every server restart. So one event could hold two answers
  with the same `"a:<n>"` id, and `Answers.matched/2` – which takes the FIRST
  answer with the cached id – could send a guest the other answer's words in
  the host's name. New answers get UUID ids (`Answers.new_id/0`).

  This repairs the lists already doubled: in each event's `"answers"` store
  row, the first answer with an id keeps it and every later one with the same
  `a:` id gets a fresh `a:<uuid>`. Order and every other field are kept. Live
  (`live:`) and Q&A (`qa:`) ids are derived, never counted, and left alone.

  A repaired event's `"answer_matches"` cache is emptied: a cached id may have
  been picked for either twin, so every waiting question is looked at again –
  the same thing `Answers.put_items/2` does whenever the list changes.

  Not reversible: the doubled ids were the bug.
  """
  use Ecto.Migration

  @repair """
  WITH fixed AS (
    UPDATE build_stores AS s
       SET value = jsonb_set(s.value, '{items}', f.items), updated_at = now()
      FROM (
        SELECT id,
               jsonb_agg(
                 CASE WHEN rn > 1
                      THEN jsonb_set(item, '{id}', to_jsonb('a:' || gen_random_uuid()::text))
                      ELSE item END
                 ORDER BY ord) AS items
          FROM (
            SELECT s.id, e.item, e.ord,
                   CASE WHEN e.item->>'id' LIKE 'a:%'
                        THEN row_number() OVER (PARTITION BY s.id, e.item->>'id' ORDER BY e.ord)
                        ELSE 1 END AS rn
              FROM build_stores AS s
              CROSS JOIN LATERAL jsonb_array_elements(
                CASE WHEN jsonb_typeof(s.value->'items') = 'array' THEN s.value->'items' ELSE '[]'::jsonb END
              ) WITH ORDINALITY AS e(item, ord)
             WHERE s.key = 'answers'
          ) AS x
         GROUP BY id
        HAVING bool_or(rn > 1)
      ) AS f
     WHERE s.id = f.id
    RETURNING s.build_id
  )
  UPDATE build_stores AS m
     SET value = '{}'::jsonb, updated_at = now()
   WHERE m.key = 'answer_matches'
     AND m.build_id IN (SELECT build_id FROM fixed)
  """

  @doc "The repair, for the test that runs it against real rows."
  def repair_sql, do: @repair

  def up, do: execute(@repair)

  def down, do: :ok
end
