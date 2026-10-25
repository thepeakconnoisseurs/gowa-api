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
| CHATWOOT_INBOX_ID | 5 | inbox "GOWA Peakwine", Channel::Api |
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
