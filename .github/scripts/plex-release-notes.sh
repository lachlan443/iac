#!/usr/bin/env bash
# Posts Plex Media Server release notes on a Renovate Plex PR.
#
# Renovate can only take release notes from GitHub releases or changelog
# files. Plex is closed source and the linuxserver/docker-plex releases are CI
# stubs, but Plex publishes the notes for the current public release in its
# update API. This reads them and writes a "Release Notes" section into the PR
# body, where Renovate puts notes for other packages. Renovate rewrites the
# body on each run; its edit re-runs this workflow, which puts the section
# back. Edits made with the workflow token don't trigger workflows, so this
# can't loop.
#
# Usage: plex-release-notes.sh <pr-number> [--dry-run]
# Needs: gh (authenticated), curl, jq. GH_REPO selects the repo (default: the
# current one).
set -euo pipefail

PR="${1:?usage: plex-release-notes.sh <pr-number> [--dry-run]}"
DRY_RUN="${2:-}"
API="https://plex.tv/api/downloads/5.json"
FORUM="https://forums.plex.tv/t/plex-media-server/30447"
START="<!-- plex-release-notes:start -->"
END="<!-- plex-release-notes:end -->"
LEGACY_MARKER="<!-- plex-release-notes -->"  # comments posted by the first version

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
  date_part=""
  if [[ -n "$released" ]]; then
    date_part=" ($(date -u -d "@$released" +%Y-%m-%d 2>/dev/null || date -u -r "$released" +%Y-%m-%d))"
  fi
  notes="<details>
<summary>Plex Media Server ${full%%-*}${date_part}</summary>

#### New

${added:-_None listed._}

#### Fixed

${fixed:-_None listed._}

From Plex's update API (\`$API\`). Full history: [Plex forum]($FORUM).

</details>"
else
  notes="Plex's update API now lists ${full%%-*}, not $target, so the notes for $target aren't available from it. See the [Plex forum]($FORUM)."
fi

section="$START
### Release Notes

$notes

$END"

old_body="$(gh pr view "$PR" --json body -q .body)"

# Replace an existing section, else insert it before Renovate's
# "---" + "### Configuration" divider, else append it.
new_body="$(OLD="$old_body" SECTION="$section" START="$START" END="$END" python3 - <<'PY'
import os, re
body, section, start, end = (os.environ[k] for k in ("OLD", "SECTION", "START", "END"))
pattern = re.compile(re.escape(start) + r".*?" + re.escape(end), re.S)
if pattern.search(body):
    out = pattern.sub(lambda _: section, body, count=1)
else:
    anchor = re.search(r"\n---\n\s*\n### Configuration", body)
    if anchor:
        out = body[:anchor.start()] + "\n\n" + section + "\n" + body[anchor.start():]
    else:
        out = body.rstrip("\n") + "\n\n" + section + "\n"
print(out, end="")
PY
)"

if [[ "$DRY_RUN" == "--dry-run" ]]; then
  printf '%s\n' "$new_body"
  exit 0
fi

if [[ "$new_body" == "$old_body" ]]; then
  echo "Release notes already up to date on #$PR"
else
  gh pr edit "$PR" --body "$new_body" >/dev/null
  echo "Wrote release notes into the body of #$PR"
fi

# Remove the comment the first version of this script posted.
repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
for id in $(gh api "repos/$repo/issues/$PR/comments" --paginate \
  -q ".[] | select(.body | startswith(\"$LEGACY_MARKER\")) | .id"); do
  gh api -X DELETE "repos/$repo/issues/comments/$id" >/dev/null
  echo "Removed old release notes comment $id"
done
