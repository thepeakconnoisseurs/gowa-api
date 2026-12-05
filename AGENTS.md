<!-- bmad:context -->
<!-- Verified 2026-10-26 against 2c55ac8. Managed by bmad-project-context; edits inside this block are replaced on refresh. Keep anything you want preserved outside the markers. -->

# Working on GOWA

GOWA is a Go WhatsApp API server using whatsmeow, Fiber, and SQLite. The Go module
and local runtime directory are `src/`. `rest` also mounts MCP at `/mcp` when
enabled; both transports share the same device manager and usecases.

## Policy

- Never push to `origin` without explicit user approval.
- All Go code follows the official Go style guides — Effective Go and
  Go Code Review Comments (go.dev/wiki/CodeReviewComments); `gofmt`/`go vet`
  clean is the floor, not the bar.

## WhatsApp protocol verification

- [whatsmeow](https://github.com/tulir/whatsmeow) is GOWA's base WhatsApp library.
  Every agent working on WhatsApp protocol behavior must verify relevant assumptions
  against upstream source and documentation before implementing or reviewing changes.
- Use the version pinned in `src/go.mod` (and any applicable module replacement).
  Inspect the matching module source or upstream revision; do not assume upstream
  `main` matches GOWA's dependency. This applies to messages, events, JIDs, receipts,
  presence, authentication, sessions, and protocol types.
- Identify the upstream files or symbols checked in the work summary. If the relevant
  source is unavailable or behavior remains uncertain, state that limitation rather
  than claiming protocol verification. Preserve GOWA's own API contracts and
  application behavior when integrating upstream behavior.

## Working scope and completion

- Use the applicable scoped `AGENTS.md` and task-relevant source. The entry points
  below are routing hints; follow the ones needed for the affected behavior.
- For multi-step work, identify the requested outcome and how to verify it. Continue
  through implementation, relevant checks, and fixes caused by the change. When the
  request includes running or inspecting the result, include that in completion.
  If blocked, report what remains and the specific missing input or access.
- Preserve unrelated working-tree changes. Keep `.env`, SQLite databases, session
  data, QR codes, generated media, and history dumps out of commits.
- Local tests using temporary databases, mocks, and fake clients can be run and
  repaired within the task without repeated approval. Running the app against saved
  sessions can reconnect real WhatsApp devices; use that runtime only within the
  user's authorized scope.

## Task entry points

- DTOs and interfaces: [domains](src/domains/AGENTS.md). Business orchestration:
  [usecases](src/usecase/AGENTS.md). Input rules: [validation](src/validations/AGENTS.md).
- REST, MCP, and websocket transport: [UI adapters](src/ui/AGENTS.md). For MCP
  authentication, use [the OAuth guide](docs/mcp-oauth.md).
- Device lifecycle, events, JIDs, and presence: [WhatsApp infrastructure](src/infrastructure/whatsapp/AGENTS.md).
  For webhook payload changes, consult [the payload contract](docs/webhook-payload.md).
- SQL queries, migrations, and cleanup: [chat storage](src/infrastructure/chatstorage/AGENTS.md).
- Chatwoot routing, live sync, and history: [Chatwoot infrastructure](src/infrastructure/chatwoot/AGENTS.md).
  Setup or routing-mode changes: [configuration](docs/chatwoot.md).
  Direct Postgres changes: [scoped guide](src/infrastructure/chatwoot/pgimport/AGENTS.md).
- Update [Chatwoot integration status](docs/chatwoot-integration-status.md) on every
  Chatwoot integration change; it is the living operational log and the sync gate
  checks it.
- Changing send behavior, rate limits, or WhatsApp network calls? Read
  [the ban-risk guide](docs/ban-risk-mitigation.md) first — verified pacing rules
  for the unofficial WhatsApp surface.
- Browser UI: the `gowa-ui` dashboard — a separate project released as one
  self-contained HTML file, downloaded and cached at runtime by
  `src/infrastructure/uiasset/` (repo, asset name, and optional SHA-256 pin live in
  `src/config/settings.go`); no UI source lives in this repo.
- Startup and configuration: `src/cmd/root.go`, `src/cmd/rest.go`,
  `src/cmd/helpers.go`, `src/config/settings.go`, and `src/.env.example`. Configuration
  and service wiring use package globals; flags override env/Viper and `.env` defaults.
- Packaging: `docker/golang.Dockerfile`, `docker/entrypoint.sh`, and `.github/workflows/`.
  Read toolchain versions from those files and `src/go.mod`. `AppVersion` is a source
  constant in `src/config/settings.go`; release builds do not inject it with ldflags.
  Release jobs require a pushed tag and generate GoReleaser configuration in `/tmp`;
  there is no committed `.goreleaser.yml`. Docker image publication is tag/manual driven.
- Publishing a stable release: use [new-release](.agents/skills/new-release/SKILL.md)
  only when explicitly invoked. For an existing release's notes, use
  [update-release-note](.agents/skills/update-release-note/SKILL.md).

## Cross-layer contracts

- Keep transport parsing in `ui/`, orchestration in `usecase/`, and DTOs/interfaces
  in `domains/`. Preserve JSON/form fields used by REST, MCP, and browser clients.
- User-facing chat/message access must carry device scope. After login, storage
  uses `client.Store.ID.ToNonAD().String()`, not the user-facing device alias.
- Repository interface changes must reach all three layers:
  `src/domains/chatstorage/interfaces.go`, `src/infrastructure/chatstorage/sqlite_repository.go`,
  and `src/infrastructure/whatsapp/chatstorage_wrapper.go`.
- Tests that mutate config, package globals, or scheduler state stay serial and
  restore that state. Use existing colocated test helpers and stubs.

## Local commands and validation

Run Go commands from `src/` — `go test ./path/to/affected/package/...` for the
affected behavior, or `go test ./...`, `go vet ./...`, `go build -o whatsapp .`.

Choose checks for the changed behavior. Use the full suite for shared contracts,
startup, or broad changes. After relevant checks pass, repeat or broaden them only
for new edits, failures, or unresolved risks. For Markdown-only changes, check the
diff and references; application tests are unnecessary. Report checks actually run
and any unverified behavior.
Default SQLite builds use CGO; `-tags purego` selects `modernc.org/sqlite` when that
build variant is relevant. Run `go mod tidy` when changing dependencies.

For an authorized runtime check, `go run . rest` starts the server. Runtime paths
are relative to the process directory. Direct runs use `src/storages`
and `src/statics`; Docker Compose mounts the root-level directories into `/app`.
Keep these paths excluded from hot reload in `src/.air.toml`. The Docker entrypoint
fixes volume ownership before dropping to `gowauser`.

## Upstream sync (custom fork) — MANDATORY

This `main` is a customized fork of `aldinokemal/go-whatsapp-web-multidevice`
(remote `upstream`; team fork is `origin`). Before any `fetch`/`merge`/`pull`
from `upstream`, follow [docs/upstream-sync.md](docs/upstream-sync.md) exactly,
or run `scripts/upstream-sync.sh`. Core rule: locally customized files
(`docker-compose.yml` fully; `.gitignore` entries `.agents`, `_bmad*`; the custom CI
`.github/workflows/build-custom-dockerhub.yaml`; the generated `docs/` knowledge set)
MUST keep the local version through every upstream merge — a clean auto-merge can
still silently take the upstream side when only upstream changed a file since the
last merge, so the restore and marker-verification steps are mandatory even without
conflicts. Forbidden: `-X theirs/-X ours`, `checkout upstream/main -- <path>`,
`reset --hard`, rebasing `main` onto upstream, force-push, and pushing to
`upstream` (read-only). When adding a new customized file, update the inventory
and the script markers in the same change.

<!-- /bmad:context -->
