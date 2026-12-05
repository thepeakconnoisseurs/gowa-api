# Chatwoot Integration Status — gowa-api Custom Fork (OPERATIONAL REFERENCE)

> Living document: current state, decisions, incidents, and progress of the
> GoWA <-> Chatwoot integration on THIS deployment. Update it whenever the
> integration config changes. Mechanics reference: docs/chatwoot.md (upstream).
> Protected custom file (docs/upstream-sync.md inventory).

## Current configuration (src/.env, lines ~81-91; file is gitignored)

| Key | Value | Note |
|---|---|---|
| CHATWOOT_ENABLED | true | since 2026-10-25 |
| CHATWOOT_URL | http://chatwoot-cw-rails-1:3000 | internal docker DNS, shared network n8n-tpc |
| CHATWOOT_API_TOKEN | (secret, .env only) | copied from operator CLI env; admin account |
| CHATWOOT_ACCOUNT_ID | 2 | numeric, from CLI audit |
| CHATWOOT_INBOX_ID | 5 | inbox renamed by operator to "Odoo Customer" (was "GOWA Peakwine"), Channel::Api |
| CHATWOOT_DEVICE_ID | peakwine | WA number 6281410018900 (proxied via DataImpulse ID) |
| CHATWOOT_WEBHOOK_SECRET | (secret, .env only) | 48-hex |
| CHATWOOT_WEBHOOK_URL | https://gowa.peakwine.id/chatwoot/webhook?secret=... | public reverse proxy (Chatwoot validates URL format) |
| CHATWOOT_IMPORT_MESSAGES | false | DISABLED after incident (see below) |
| CHATWOOT_DAYS_LIMIT_IMPORT_MESSAGES | 180 | dormant while import is false |
| CHATWOOT_IGNORE_JIDS | @g.us | ALL groups never mirrored (live + import) |
| CHATWOOT_CONVERSATION_PENDING | true | new conversations land in pending/unassigned queue (operator chatbot workflow), since 2026-10-26 |
| CHATWOOT_MESSAGE_DELETE | true | two-way delete sync via durable links, since 2026-10-26 |
| CHATWOOT_MESSAGE_READ | true | marks latest unread inbound WA message read AFTER an agent reply (never on open); WA receipts update Chatwoot last_seen, since 2026-10-26 |
| CHATWOOT_SIGN_MSG | false | TRIAL 2026-10-26 rejected by operator (prefix disliked); keep off |
| CHATWOOT_REOPEN_CONVERSATION | (unset -> default true) | src/.env line commented; settings.go default true keeps resolved copies reopenable |

## Topology

- gowa-api (networks: gowa-api, n8n-tpc) <-> chatwoot-cw-rails-1 (networks: cw-local,
  n8n-tpc) — shared `n8n-tpc`, resolved by container DNS names.
- Agent replies: Chatwoot -> https://gowa.peakwine.id (reverse proxy) ->
  host 127.0.0.1:3500 -> /chatwoot/webhook (pre-auth route, secret-authenticated;
  verified 200 with secret, 401 without).
- WA -> Chatwoot forwarding: internal REST to chatwoot-cw-rails-1:3000.
- Chatwoot Postgres: chatwoot-cw-postgres-1 (pgvector/pg17, network cw-local only).
  Direct-Postgres history import would require attaching gowa to cw-local.

## Progress log

- 2026-10-25: audit via chatwoot CLI (inboxes/agents) + docker network inspection.
  Operator created inbox 5 "GOWA Peakwine" with the generated webhook URL.
  Full CHATWOOT_* block written; restart; verification passed: auto-sync started
  (backend=REST days=180 media=true groups=true), webhook auth 200/401, health 200.
- INCIDENT 2026-10-25: auto-sync flooded the helpdesk with historical chats
  (1,605 chats found; groups included by default; operator wanted NO history
  sync at all). No WhatsApp-ban risk (sync only reads local SQLite and writes
  Chatwoot API), but workspace pollution + heavy API load.
- REMEDIATION 2026-10-25: CHATWOOT_IMPORT_MESSAGES=false +
  CHATWOOT_IGNORE_JIDS=@g.us; restart; verified no sync trigger on reconnect.
  Groups permanently excluded from the helpdesk.
- PENDING: (1) purge backfill-created conversations in inbox 5 — KEEP contacts
  (account-scoped, shared with the WABA inboxes); (2) verify a live 1:1 inbound
  message lands in inbox 5 (operator's earlier test did not appear; cause
  unverified — old container logs were lost on recreate); (3) decide on
  CHATWOOT_MESSAGE_READ / CHATWOOT_MESSAGE_DELETE / CHATWOOT_SIGN_MSG (all
  default: off/off/off).

- 2026-10-26: enabled CHATWOOT_CONVERSATION_PENDING (chatbot triage queue), CHATWOOT_MESSAGE_DELETE (two-way delete sync), CHATWOOT_MESSAGE_READ (read-on-reply only — clarif. with operator: no read-on-open), CHATWOOT_SIGN_MSG (trial, agent signature).
- 2026-10-26: SIGN_MSG trial rejected (operator disliked the prefix) - disabled again. MESSAGE_DELETE and MESSAGE_READ stay enabled.
- 2026-10-26: purged all 294 backfill conversations from inbox 5 via Chatwoot API (strict per-record inbox_id==5 verification; two passes because of Chatwoot 429 rate limiting - use ~1 delete/sec with backoff). Contacts preserved. Inbox 5 is now clean for live traffic.
- 2026-10-26: BULK COPY inbox 1 -> inbox 5 via direct Postgres (operator approved, no
  pg_dump; single transaction ~11s): 1,191 contact_inboxes (source_id wa_id@s.whatsapp.net
  derived from inbox-1 ci.source_id digits, phone_number fallback), 1,467 conversations
  (status open, assignee uid 2 Peakwine, display_id 2779-4245, provenance key
  gowa_copy_src_id in additional_attributes), 13,596 messages (source_id
  GOWACOPY:<src message id>, original created_at preserved), 254 attachments (meta key
  gowa_copy_src_id) + 242 shared-blob active_storage_attachments. Post-checks passed:
  1467/1467 identical per-conv message counts, 0 display_id duplicates, 0 marker
  leakage, inbox 1 untouched. Rails restarted (cache flush); API meta: all_count=1478
  (11 live + 1467 copies), assigned/mine=1467 to uid 2. Idempotent re-run ready (helper
  indexes idx_conv_gowa_copy_src, idx_msg_copy_marker): re-run appends new inbox-1
  messages to the copies; append-only, never deletes; inbox-1 status changes/deletions
  do not propagate. 11 contacts now have 2 threads in inbox 5 (live GOWA conv + copied
  history). Copied history has no GOWA message links, so read/delete sync applies only
  to future live messages.
  Re-run via scripts/chatwoot-copy-inbox1-to-5.sh (--dry-run / --run); verified re-run appended a 26-message/2-attachment delta. Live GOWA traffic continues copied threads (copy of conv 1090 / Tulus Michael received 24 live WAID: messages within the hour), so post-check count diffs on such conversations are expected.
- 2026-10-26 (later): re-run #2 of scripts/chatwoot-copy-inbox1-to-5.sh --run: appended
  14 new inbox-1 messages (0 new conversations/attachments); dry-run delta back to
  0/0/0/0. Post-check 3 convs n_dst>n_src proven benign: copied threads 3268/4240/2826
  (src 1090/2465/189) carry live WAID: messages (33/11/1) on top of complete copies
  (65/53/32 = exact source counts). Operator added all collaborator agents as inbox-5
  members except uid 10 Peakwine Aston Pasteur (fallback to uid 2 per operator rule).
  Manual UI edits on copy 4240 detected and preserved by later propagation.
- 2026-10-26 (fix): DUAL-THREAD CLEANUP + ASSIGNMENT MIRROR (operator approved; direct
  Postgres, 2 transactions, ON_ERROR_STOP + table lock + idempotent guards; verified
  against baseline snapshots AND read-only chatwoot CLI):
  (A) MERGE: the 9 dual live+copy threads (live convs 2756/2757/2762/2765/2767/2769/
  2774/2775/2777, all created BEFORE the bulk copy) — moved 98 live messages into
  their copies (source_id WAID: preserved, so GOWA read/delete links stay intact;
  attachments follow message_id), refreshed last_activity, deleted ONLY the 9 emptied
  convs (guard: zero remaining messages AND contact has a copy; mapping recomputed
  inside the transaction, not from stale ids). Live-only convs 2761/2776 survived.
  Result: inbox 5 = 1,467 copies + 2 live = 1,469; dual pairs 0. Per-copy message
  counts matched pre-computed values exactly (75/157/10/10/10/22/4/17/20). Contact
  profile panels still list inbox-1 + inbox-5 conversations side by side — that is
  the mirror design (cross-inbox), not duplication.
  (B) ASSIGNMENT MIRROR (strict "ikuti inbox 1"): UPDATE 1,466 copies (guard
  assignee_id=2, so manually-edited conv 4240 untouched): assignee = source assignee;
  Aston Pasteur (uid 10, not an inbox-5 member) -> uid 2 Peakwine (49 convs);
  source-unassigned -> NULL (130). team_id mirrored from source. Participants mirrored:
  3,963 rows inserted (4,015 source rows minus 52 Aston rows; inbox-5 members only;
  NOT EXISTS dedup) -> 3,964 rows across 1,387 copies. Post-checks: 0 assignee
  mismatches, 0 team mismatches; final distribution Papaya 180 / Setiabudi 162 /
  unassigned 130 / Mercure 114 / Dago 111 / Peakwine 106 (57 own + 49 Aston fallback) /
  Mason Pine 103 / Transmart 85 / Holiday Inn 57 / Trans Luxury 52 / Kedai 49 /
  Lodge 49 / Siliwangi 45 / Aston Tropicana 43 / Delonix 38 / Ayunadi 36 /
  Private Lounge 32 / Trans Hotel Jakarta 22 / Arion 20 / Hilton 17 / Royal Palace 14 /
  Bobby 2. CLI cross-check (read-only): samples 2925 (ex-Aston -> Peakwine + team
  aston pasteur), 2840 (Papaya), 2780 (unassigned), merged 4205, and contact 12741
  (exactly 1 inbox-5 conv) all match SQL. Rails restarted for cache flush.
  NOTE for future scripts: rails container has no bash/curl — use `sh -c` and a fixed
  sleep for health waits. chatwoot CLI api list responses wrap counts at .data.meta.
  FUTURE RE-RUNS of the copy script still hardcode ASSIGNEE_UID=2 for NEW
  conversations; if assignment mirror matters for new copies, re-run the mirror SQL
  afterwards (it is idempotent via the assignee_id=2 guard).
- 2026-10-26 (fix 2): ANDINI COPY+COPY DUAL (operator-flagged as still double). Root
  cause: contact 11545 "Andini" carries TWO wa_ids in inbox 1 (6282122787587 ->
  conv 922; 6282122787507 -> conv 973; numbers differ by one digit), so the bulk copy
  mirrored BOTH -> inbox 5 had 3172 + 3128. This is a copy+copy pair on one contact —
  NOT the live+copy shape fix (A) keyed on, which is why it slipped through. LESSON:
  dedupe key must be the customer identifier (phone), across ALL pair shapes.
  Fix (transaction, guarded): moved 5 messages 3172 -> 3128 (kept 3128 = primary
  number 7507 = contact phone_number, 29+5=34 msgs), deleted emptied 3172, refreshed
  last_activity; 3172 had no participants. Kept BOTH contact_inboxes (3823/7507,
  4998/7587): GOWA resolution is contact-scoped, so a message from either number
  lands in the single thread 3128. Side effect accepted: future inbox-1 messages on
  src 973 will not copy (its copy row is gone; inbox 1 is pending retirement).
  COMPLETENESS PROOF (SQL + read-only CLI, all must stay 0): contacts with >1 conv
  in inbox 5 = 0; phone numbers (ci source_id digits) with >1 conv in inbox 5 = 0;
  duplicate contacts by phone in account 2 = 0; API shows exactly [{3128, open}] for
  contact 11545. Inbox 5 now: 1,466 copies + 2 live = 1,468 convs. Operator is
  evaluating retiring inbox 1 (WABA); per the dual-channel diagnosis, removing the
  number from WABA returns inbound 1:1 traffic to GOWA/inbox 5.
- 2026-10-26 (fix 3): LABEL MIRROR inbox 1 -> copies (operator approved; additive,
  idempotent). Data model on this build: labels = taggings (context='labels',
  polymorphic Conversation/Contact) + tags (name globally unique; NO account_id/color
  in this schema) + TWO denormalizations the app reads: conversations.
  cached_label_list (CSV served by the conversation API serializer — see
  conversation.rb cached_label_list_array) and tags.taggings_count (counter cache).
  Executed: (1) INSERT 3,428 taggings reusing source tag_id with NOT EXISTS guard —
  the unique index taggings_idx includes NULL tagger columns which Postgres treats as
  always distinct, so ON CONFLICT cannot be used; (2) UPDATE 29 tags.taggings_count
  to actual; (3) after API verification exposed that labels still served [] — root
  cause: serializer reads cached_label_list, not taggings — UPDATE 1,466 copies'
  cached_label_list from taggings (CSV, Rails convention, empty string when no
  label). LESSON (now a rule below): direct SQL label writes MUST touch all three
  layers; a Rails restart does NOT help because cached_label_list is a DB column,
  not a runtime cache. Post-checks: per-label copy counts == inbox 1 for all 12
  labels in use (single expected diff 'order' 1,315 vs 1,314 = the pre-existing
  manual label on 4240, preserved); 0 duplicate (tag, conv) pairs; 1,321 labeled
  copies = 1,320 mirrored + 1 manual; consistency check cached_label_list vs
  taggings = 0 mismatches. FINAL API verification: 2815 [active_buyer, order,
  wine_buyer], 2817 [order, wine_buyer], 2828 [order, spirit_buyer, wine_buyer],
  4240 [order] intact, unlabeled copies []. Contact-level labels (38,010 taggings)
  intentionally NOT copied: contacts are shared across inboxes so they already
  apply to inbox 5. Re-run the label SQL after future copy re-runs (idempotent,
  additive; label deletions in inbox 1 are never propagated).
- 2026-12-06: UPSTREAM SYNC v9.7.0 -> v9.12.0 (merge a00d2eb, 108 commits; procedure
  docs/upstream-sync.md, backup branch backup/pre-upstream-sync-20261206). Upstream
  heavily developed the Chatwoot surface this range: agent replies threaded as
  quoted WhatsApp replies (#885/#950/#979), revoke-on-WA-on-Chatwoot-delete (#900,
  interacts with CHATWOOT_MESSAGE_DELETE=true), no-reopen-of-resolved-on-history-sync
  (#822, interacts with CHATWOOT_REOPEN_CONVERSATION default), CHATWOOT_EVENTS
  filter (#974), proxy-compatible API token headers (#912, relevant: CHATWOOT_URL is
  internal docker DNS), signed per-device webhooks (#914), poll options display
  (#949). Env semantics above NOT yet re-verified against the new code; watch on
  next operator session. Validation at merge time: go vet clean, full go test suite
  green (in golang:1.26-alpine3.23 container; pkg/utils initially failed only due
  to a read-only source mount, passed on re-run), AppVersion now v9.12.0.
- 2026-12-06 (deploy): pushed main 0e0e639..8d8c1db to origin; CI build-custom-dockerhub
  run 47567045091 built and pushed peakwine/gowa-api:latest (3m25s); host redeployed
  via docker compose pull + up -d. Found the service had been DOWN since ~2026-11-04
  (container absent, session DBs last touched 2026-11-04; restart policy on-failure
  did not survive whatever removed the container). Verified: container Up,
  /app/info reports v9.12.0, chatwoot_enabled true, port 127.0.0.1:3500 bound,
  dashboard asset v1.12.0. OPEN: device peakwine session was deleted during the
  outage - operator must re-pair via QR (dashboard /app/login, device peakwine);
  after re-pair, verify inbox-5 live sync and the v9.12.0 env watchpoints above.

## Rules for agents working on this integration

- NEVER enable CHATWOOT_IMPORT_MESSAGES without explicit operator request;
  auto-sync includes groups and deep history by default. If history is wanted,
  prefer manual POST /chatwoot/sync with include_groups=false and a small
  days_limit.
- Helpdesk scope here is 1:1 chats only (@g.us is ignored).
- Never bulk-delete Chatwoot contacts — they are shared across inboxes of
  account 2. Delete conversations of inbox 5 only.
- The webhook URL must stay in the public-domain form (Chatwoot URL validation);
  the internal container URL is only for CHATWOOT_URL.
- Deduplication standard (operator-set): ONE conversation per customer in inbox 5,
  customer identity = phone number. Check every pair shape (live+copy, copy+copy,
  cross-contact) and prove completeness with zero-scans + read-only API checks.
- Direct-SQL label writes must update ALL THREE layers: taggings,
  conversations.cached_label_list (CSV the API serves), and tags.taggings_count.
  A Rails restart does not refresh cached_label_list — it is a column, not a cache.
