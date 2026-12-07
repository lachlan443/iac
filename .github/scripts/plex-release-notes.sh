#!/usr/bin/env bash
# Posts Plex Media Server release notes on a Renovate Plex PR.
#
# Renovate can only take release notes from GitHub releases or changelog
# files. Plex is closed source and the linuxserver/docker-plex releases are CI
# stubs, but Plex publishes the notes for the current public release in its
# update API. This reads them and posts (or updates) one comment on the PR.
#
# Usage: plex-release-notes.sh <pr-number> [--dry-run]
# Needs: gh (authenticated), curl, jq. GH_REPO selects the repo (default: the
# current one).
set -euo pipefail

PR="${1:?usage: plex-release-notes.sh <pr-number> [--dry-run]}"
DRY_RUN="${2:-}"
API="https://plex.tv/api/downloads/5.json"
FORUM="https://forums.plex.tv/t/plex-media-server/30447"
MARKER="<!-- plex-release-notes -->"

# Target version from the Renovate title, e.g. "... ( 1.43.5 → 1.43.6 )".
title="$(gh pr view "$PR" --json title -q .title)"
target="$(sed -nE 's/.*→ *([0-9]+(\.[0-9]+)+) *\).*/\1/p' <<<"$title")"
if [[ -z "$target" ]]; then
  echo "No target version in PR title: $title" >&2
  exit 1
fi

json="$(curl -fsSL --retry 3 "$API")"
full="$(jq -r '.computer.Linux.version' <<<"$json")"   # e.g. 1.43.6.11212-fa660d0cd
released="$(jq -r '.computer.Linux.release_date // empty' <<<"$json")"

# Turn Plex's newline-separated items into a markdown list.
items() { jq -r --arg k "$1" '.computer.Linux[$k] // "" | split("\n") | map(select(length > 0)) | map("- " + .) | join("\n")' <<<"$json"; }

if [[ "$full" == "$target" || "$full" == "$target".* ]]; then
  added="$(items items_added)"
  fixed="$(items items_fixed)"
  date_line=""
  if [[ -n "$released" ]]; then
    date_line=" (released $(date -u -d "@$released" +%Y-%m-%d 2>/dev/null || date -u -r "$released" +%Y-%m-%d))"
  fi
  body="$MARKER
## Plex Media Server ${full%%-*} release notes${date_line}

### New
${added:-_None listed._}

### Fixed
${fixed:-_None listed._}

From Plex's update API (\`$API\`). Full history: [Plex forum]($FORUM)."
else
  body="$MARKER
## Plex Media Server $target release notes

Plex's update API now lists ${full%%-*}, not $target, so the notes for $target aren't available from it. See the [Plex forum]($FORUM)."
fi

if [[ "$DRY_RUN" == "--dry-run" ]]; then
  printf '%s\n' "$body"
  exit 0
fi

repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
existing="$(gh api "repos/$repo/issues/$PR/comments" --paginate \
  -q ".[] | select(.body | startswith(\"$MARKER\")) | .id" | head -n1)"

if [[ -n "$existing" ]]; then
  gh api -X PATCH "repos/$repo/issues/comments/$existing" -f body="$body" >/dev/null
  echo "Updated release notes comment $existing on #$PR"
else
  gh pr comment "$PR" --body "$body" >/dev/null
  echo "Posted release notes on #$PR"
fi
