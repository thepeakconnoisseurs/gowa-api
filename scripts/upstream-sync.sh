#!/usr/bin/env bash
# upstream-sync.sh - MANDATORY safe sync from upstream for the customized gowa fork.
# Run from anywhere inside the repo: scripts/upstream-sync.sh
# Rules and rationale: docs/upstream-sync.md (read it before editing this script).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# Files whose LOCAL version is authoritative during upstream merges.
PROTECTED_PATHS=(docker-compose.yml .github/workflows/build-custom-dockerhub.yaml scripts/chatwoot-copy-inbox1-to-5.sh)

# .gitignore is union-merged: these local entries must survive every sync.
REQUIRED_GITIGNORE_ENTRIES=(".claude" ".agents" "_bmad*" ".gemini/" ".codex/")

verify() {
  local fail=0
  grep -q '127\.0\.0\.1:3500:3000' docker-compose.yml      || { echo "VERIFY FAIL: docker-compose.yml lost the 127.0.0.1:3500 bind"; fail=1; }
  grep -q 'n8n-tpc' docker-compose.yml                     || { echo "VERIFY FAIL: docker-compose.yml lost the n8n-tpc network"; fail=1; }
  grep -q 'container_name: gowa-api' docker-compose.yml    || { echo "VERIFY FAIL: docker-compose.yml lost container_name: gowa-api"; fail=1; }
  grep -q 'peakwine/gowa-api' .github/workflows/build-custom-dockerhub.yaml \
    || { echo "VERIFY FAIL: custom CI workflow missing or lost its image name"; fail=1; }
  grep -q 'WHATSAPP_PROXY' docs/ban-risk-mitigation.md || { echo "VERIFY FAIL: ban-risk mitigation guide missing"; fail=1; }
  grep -q 'CHATWOOT_IGNORE_JIDS' docs/chatwoot-integration-status.md || { echo "VERIFY FAIL: chatwoot integration status doc missing"; fail=1; }
  grep -q '^## Local operator tooling' docs/chatwoot.md || { echo "VERIFY FAIL: docs/chatwoot.md lost the local operator tooling section"; fail=1; }
  grep -q 'gowa_copy_src_id' scripts/chatwoot-copy-inbox1-to-5.sh || { echo "VERIFY FAIL: chatwoot bulk-copy script missing"; fail=1; }
  grep -q '^## Upstream sync (custom fork)' AGENTS.md || { echo "VERIFY FAIL: AGENTS.md lost the upstream-sync section"; fail=1; }
  grep -q '<!-- bmad:context -->' AGENTS.md || { echo "VERIFY FAIL: AGENTS.md lost its managed-block markers - re-wrap manually"; fail=1; }
  local e
  for e in "${REQUIRED_GITIGNORE_ENTRIES[@]}"; do
    grep -qxF "$e" .gitignore || { echo "VERIFY FAIL: .gitignore lost entry: $e"; fail=1; }
  done
  [ "$fail" -eq 0 ] && echo "VERIFY OK: all custom markers intact"
  return "$fail"
}

[ -z "$(git status --porcelain)" ] || { echo "ABORT: working tree not clean. Commit or stash first."; exit 1; }

echo "== 1/6 fetch upstream =="
git fetch upstream --prune

BASE="$(git merge-base HEAD upstream/main)"
if [ "$(git rev-parse upstream/main)" = "$(git rev-parse "$BASE")" ]; then
  echo "Nothing to merge: upstream/main is already an ancestor of HEAD."
  exit 0
fi

echo "== 2/6 upstream changes touching protected files since ${BASE:0:8} =="
git diff --name-only "$BASE" upstream/main -- "${PROTECTED_PATHS[@]}" .gitignore | sed 's/^/  upstream changed: /' || true

echo "== 3/6 incoming upstream commits (head-30) =="
git log --oneline "HEAD..upstream/main" | head -30

echo "== 4/6 merge --no-ff --no-commit =="
if ! git merge --no-ff --no-commit upstream/main; then
  echo "CONFLICTS raised. Resolve NON-custom files taking upstream, then run:"
  echo "  git restore --source=HEAD --staged --worktree -- ${PROTECTED_PATHS[*]}"
  echo "then the .gitignore union step and verification from docs/upstream-sync.md, then commit."
  exit 1
fi

echo "== 5/6 enforce local authority on protected files (mandatory even when clean) =="
git restore --source=HEAD --staged --worktree -- "${PROTECTED_PATHS[@]}"
MISSING=()
for e in "${REQUIRED_GITIGNORE_ENTRIES[@]}"; do
  grep -qxF "$e" .gitignore || MISSING+=("$e")
done
if [ "${#MISSING[@]}" -gt 0 ]; then
  printf '\n# local custom entries (kept by scripts/upstream-sync.sh)\n' >> .gitignore
  printf '%s\n' "${MISSING[@]}" >> .gitignore
  git add .gitignore
  echo "  re-appended .gitignore entries: ${MISSING[*]}"
fi

# AGENTS.md: union semantics - upstream actively maintains this file, so a clean
# merge can still drop our fork-owned sections.
if ! grep -q '^## Upstream sync (custom fork)' AGENTS.md; then
  git show HEAD:AGENTS.md | sed -n '/^## Upstream sync (custom fork)/,$p' >> AGENTS.md
  git add AGENTS.md
  echo "  re-appended AGENTS.md upstream-sync section"
fi

# docs/chatwoot.md: union semantics - upstream actively maintains this file, so a
# clean merge can still drop our fork-owned tooling section.
if ! grep -q '^## Local operator tooling' docs/chatwoot.md; then
  git show HEAD:docs/chatwoot.md | sed -n '/^## Local operator tooling (custom fork)/,$p' >> docs/chatwoot.md
  git add docs/chatwoot.md
  echo "  re-appended docs/chatwoot.md local operator tooling section"
fi

echo "== 6/6 verification gate =="
if ! verify; then
  echo "ABORT: verification FAILED - merge left uncommitted for inspection (git status). Fix or 'git merge --abort'."
  exit 1
fi

git commit -m "Merge upstream/main (local customizations preserved; see docs/upstream-sync.md)"
echo "DONE. HEAD: $(git log --oneline -1)"
echo "Next: validate with 'cd src && go test ./... && go vet ./...' (or 'docker compose build')."
