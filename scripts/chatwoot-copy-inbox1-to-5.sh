#!/usr/bin/env bash
# Bulk copy conversations (with full message history) from one Chatwoot inbox to
# another via direct Postgres. Built and first executed 2026-10-26 for the
# peakwine deployment: inbox 1 (WABA official) -> inbox 5 (GOWA Channel::Api).
# See docs/chatwoot-integration-status.md (entry 2026-10-26) for the run record.
#
# Semantics (append-only, idempotent, source inbox is NEVER modified):
#   - conversations not yet copied        -> new conversation in DST (status open,
#     assignee ASSIGNEE_UID, display_id continues the account-wide sequence,
#     provenance key gowa_copy_src_id in additional_attributes)
#   - already-copied conversations        -> only NEW source messages are appended
#     (marker source_id = GOWACOPY:<src message id>)
#   - attachments                         -> row copy (meta key gowa_copy_src_id);
#     active_storage_attachments share the original blob (no byte duplication)
#   - deletions / status changes in SRC   -> never propagate to the copies
#
# Usage:
#   scripts/chatwoot-copy-inbox1-to-5.sh --dry-run   # read-only counts
#   scripts/chatwoot-copy-inbox1-to-5.sh --run       # execute (single transaction)
#
# Overrides via env: CW_PG_CONTAINER, SRC_INBOX, DST_INBOX, CW_ACCOUNT_ID,
# ASSIGNEE_UID. Defaults match this deployment.
set -euo pipefail

CW_PG_CONTAINER="${CW_PG_CONTAINER:-chatwoot-cw-postgres-1}"
SRC_INBOX="${SRC_INBOX:-1}"
DST_INBOX="${DST_INBOX:-5}"
CW_ACCOUNT_ID="${CW_ACCOUNT_ID:-2}"
ASSIGNEE_UID="${ASSIGNEE_UID:-2}"

psql_c() { docker exec -i "$CW_PG_CONTAINER" sh -c 'psql -U "${POSTGRES_USER:-chatwoot}" -d "${POSTGRES_DB:-chatwoot_production}"'; }

# JID derivation: wa_id digits of the source contact_inbox (WhatsApp's own
# identifier, same space GOWA uses), phone_number digits as fallback.
DERIVE_JID="COALESCE(NULLIF(regexp_replace(ci.source_id,'\\D','','g'),''), regexp_replace(COALESCE(co.phone_number,''),'\\D','','g')) || '@s.whatsapp.net'"

MODE="${1:-}"
if [ "$MODE" != "--dry-run" ] && [ "$MODE" != "--run" ]; then
  echo "usage: $0 --dry-run | --run" >&2
  exit 2
fi

DRY_SQL="\\pset pager off
WITH src AS (
  SELECT c.id, ci.contact_id, $DERIVE_JID AS jid
  FROM conversations c
  JOIN contact_inboxes ci ON ci.id = c.contact_inbox_id
  JOIN contacts co ON co.id = ci.contact_id
  WHERE c.inbox_id = $SRC_INBOX AND c.account_id = $CW_ACCOUNT_ID
)
SELECT
  (SELECT count(*) FROM src) AS src_convs,
  (SELECT count(*) FROM src s WHERE NOT EXISTS (
     SELECT 1 FROM conversations x WHERE x.inbox_id = $DST_INBOX AND x.account_id = $CW_ACCOUNT_ID
       AND x.additional_attributes->>'gowa_copy_src_id' = s.id::text)) AS convs_to_copy,
  (SELECT count(*) FROM src s WHERE NOT EXISTS (
     SELECT 1 FROM contact_inboxes c5 WHERE c5.inbox_id = $DST_INBOX AND c5.source_id = s.jid)) AS contact_inboxes_to_create,
  (SELECT count(*) FROM messages m WHERE m.inbox_id = $SRC_INBOX AND m.account_id = $CW_ACCOUNT_ID
     AND NOT EXISTS (SELECT 1 FROM messages y WHERE y.inbox_id = $DST_INBOX
       AND y.source_id = 'GOWACOPY:' || m.id::text)) AS msgs_to_copy,
  (SELECT count(*) FROM attachments a JOIN messages m ON m.id = a.message_id
     WHERE m.inbox_id = $SRC_INBOX
       AND NOT EXISTS (SELECT 1 FROM messages nm JOIN attachments z ON z.message_id = nm.id
          WHERE nm.inbox_id = $DST_INBOX AND nm.source_id = 'GOWACOPY:' || m.id::text
            AND z.meta->>'gowa_copy_src_id' = a.id::text)) AS attachs_to_copy;"

echo "== DRY RUN: src inbox $SRC_INBOX -> dst inbox $DST_INBOX (account $CW_ACCOUNT_ID) =="
printf '%s\n' "$DRY_SQL" | psql_c
if [ "$MODE" = "--dry-run" ]; then
  echo "== dry-run only; rerun with --run to execute =="
  exit 0
fi

RUN_SQL="\\pset pager off
\\set ON_ERROR_STOP on
\\timing on
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '300s';
LOCK TABLE conversations IN EXCLUSIVE MODE;

CREATE INDEX IF NOT EXISTS idx_conv_gowa_copy_src ON conversations ((additional_attributes->>'gowa_copy_src_id')) WHERE inbox_id = $DST_INBOX AND account_id = $CW_ACCOUNT_ID;
CREATE INDEX IF NOT EXISTS idx_msg_copy_marker ON messages (source_id) WHERE inbox_id = $DST_INBOX AND source_id LIKE 'GOWACOPY:%';

WITH jid AS (
  SELECT DISTINCT ci.contact_id, $DERIVE_JID AS jid
  FROM conversations c
  JOIN contact_inboxes ci ON ci.id = c.contact_inbox_id
  JOIN contacts co ON co.id = ci.contact_id
  WHERE c.inbox_id = $SRC_INBOX AND c.account_id = $CW_ACCOUNT_ID
)
INSERT INTO contact_inboxes (contact_id, inbox_id, source_id, hmac_verified, pubsub_token, created_at, updated_at)
SELECT contact_id, $DST_INBOX, jid, false,
       replace(gen_random_uuid()::text,'-','') || replace(gen_random_uuid()::text,'-',''), now(), now()
FROM jid
ON CONFLICT (inbox_id, source_id) DO NOTHING;

WITH todo AS (
  SELECT c.id src_id, c.contact_id, c.created_at, c.last_activity_at,
         c.additional_attributes, c.custom_attributes, c.first_reply_created_at, c.priority,
         c.contact_last_seen_at, $DERIVE_JID AS jid
  FROM conversations c
  JOIN contact_inboxes ci ON ci.id = c.contact_inbox_id
  JOIN contacts co ON co.id = ci.contact_id
  WHERE c.inbox_id = $SRC_INBOX AND c.account_id = $CW_ACCOUNT_ID
    AND NOT EXISTS (SELECT 1 FROM conversations x WHERE x.inbox_id = $DST_INBOX AND x.account_id = $CW_ACCOUNT_ID
                    AND x.additional_attributes->>'gowa_copy_src_id' = c.id::text)
),
base AS (SELECT COALESCE(MAX(display_id),0) m FROM conversations WHERE account_id = $CW_ACCOUNT_ID),
newc AS (
  SELECT t.*, b.m + row_number() OVER (ORDER BY t.src_id) AS new_display_id,
         (SELECT c5.id FROM contact_inboxes c5 WHERE c5.inbox_id = $DST_INBOX AND c5.source_id = t.jid) AS ci5_id
  FROM todo t CROSS JOIN base b
)
INSERT INTO conversations
 (account_id, inbox_id, status, assignee_id, contact_id, display_id, contact_inbox_id,
  uuid, last_activity_at, additional_attributes, custom_attributes, first_reply_created_at,
  priority, created_at, updated_at, contact_last_seen_at, status_changed_at)
SELECT $CW_ACCOUNT_ID, $DST_INBOX, 0, $ASSIGNEE_UID, n.contact_id, n.new_display_id, n.ci5_id,
  gen_random_uuid(), n.last_activity_at,
  COALESCE(n.additional_attributes,'{}'::jsonb) || jsonb_build_object('gowa_copy_src_id', n.src_id::text),
  COALESCE(n.custom_attributes,'{}'::jsonb), n.first_reply_created_at, n.priority,
  n.created_at, now(), n.contact_last_seen_at, now()
FROM newc n
WHERE n.ci5_id IS NOT NULL;

WITH todo AS (
  SELECT m.*,
    (SELECT x.id FROM conversations x WHERE x.inbox_id = $DST_INBOX AND x.account_id = $CW_ACCOUNT_ID
       AND x.additional_attributes->>'gowa_copy_src_id' = m.conversation_id::text) AS new_conv
  FROM messages m
  WHERE m.inbox_id = $SRC_INBOX AND m.account_id = $CW_ACCOUNT_ID
    AND NOT EXISTS (SELECT 1 FROM messages y WHERE y.inbox_id = $DST_INBOX AND y.source_id = 'GOWACOPY:' || m.id::text)
)
INSERT INTO messages
 (content, account_id, inbox_id, conversation_id, message_type, created_at, updated_at,
  private, status, source_id, content_type, content_attributes, sender_type, sender_id,
  external_source_ids, additional_attributes, processed_message_content, sentiment)
SELECT t.content, $CW_ACCOUNT_ID, $DST_INBOX, t.new_conv, t.message_type, t.created_at, now(),
  t.private, t.status, 'GOWACOPY:' || t.id::text, t.content_type, t.content_attributes,
  t.sender_type, t.sender_id, t.external_source_ids, t.additional_attributes,
  t.processed_message_content, t.sentiment
FROM todo t WHERE t.new_conv IS NOT NULL;

INSERT INTO attachments
 (file_type, external_url, coordinates_lat, coordinates_long, message_id, account_id,
  created_at, updated_at, fallback_title, extension, meta)
SELECT a.file_type, a.external_url, a.coordinates_lat, a.coordinates_long, nm.id, $CW_ACCOUNT_ID,
  a.created_at, now(), a.fallback_title, a.extension,
  COALESCE(a.meta,'{}'::jsonb) || jsonb_build_object('gowa_copy_src_id', a.id::text)
FROM attachments a
JOIN messages m ON m.id = a.message_id AND m.inbox_id = $SRC_INBOX AND m.account_id = $CW_ACCOUNT_ID
JOIN messages nm ON nm.inbox_id = $DST_INBOX AND nm.account_id = $CW_ACCOUNT_ID AND nm.source_id = 'GOWACOPY:' || m.id::text
WHERE NOT EXISTS (SELECT 1 FROM attachments z WHERE z.message_id = nm.id AND z.meta->>'gowa_copy_src_id' = a.id::text);

INSERT INTO active_storage_attachments (name, record_type, record_id, blob_id, created_at)
SELECT asa.name, 'Attachment', na.id, asa.blob_id, now()
FROM active_storage_attachments asa
JOIN attachments a ON asa.record_id = a.id AND asa.record_type = 'Attachment'
JOIN messages m ON m.id = a.message_id AND m.inbox_id = $SRC_INBOX
JOIN attachments na ON na.meta->>'gowa_copy_src_id' = a.id::text
JOIN messages nm ON nm.id = na.message_id AND nm.source_id = 'GOWACOPY:' || m.id::text
WHERE NOT EXISTS (SELECT 1 FROM active_storage_attachments z WHERE z.record_type = 'Attachment' AND z.record_id = na.id AND z.name = asa.name);

UPDATE conversations x
SET last_activity_at = COALESCE((SELECT MAX(m.created_at) FROM messages m WHERE m.conversation_id = x.id), x.last_activity_at),
    updated_at = now()
WHERE x.inbox_id = $DST_INBOX AND x.account_id = $CW_ACCOUNT_ID AND x.additional_attributes ? 'gowa_copy_src_id';

COMMIT;
"

echo "== EXECUTING =="
printf '%s\n' "$RUN_SQL" | psql_c

echo "== POST-CHECK =="
printf '%s\n' "\\pset pager off
WITH cmp AS (
  SELECT c1.id src,
    (SELECT count(*) FROM messages m WHERE m.conversation_id = c1.id) n_src,
    (SELECT count(*) FROM messages m2 JOIN conversations x ON x.id = m2.conversation_id
       WHERE x.inbox_id = $DST_INBOX AND x.additional_attributes->>'gowa_copy_src_id' = c1.id::text) n_dst
  FROM conversations c1 WHERE c1.inbox_id = $SRC_INBOX AND c1.account_id = $CW_ACCOUNT_ID)
SELECT count(*) pairs, count(*) FILTER (WHERE n_src = n_dst) identical, count(*) FILTER (WHERE n_src <> n_dst) MISMATCH FROM cmp;
SELECT count(*) dup_display_id FROM (SELECT display_id FROM conversations WHERE account_id = $CW_ACCOUNT_ID GROUP BY display_id HAVING count(*) > 1) d;" | psql_c
echo "== done (restart chatwoot rails if agents report stale lists) =="
