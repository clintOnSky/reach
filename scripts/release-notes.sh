#!/bin/bash
# Prints the CHANGELOG.md section for a version, used as the GitHub release notes.
# Usage: scripts/release-notes.sh 1.2.0   (fails if CHANGELOG.md has no section for it)
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/release-notes.sh VERSION}"
NOTES="$(awk -v v="$VERSION" '
  /^## / { if (found) exit; found = ($2 == v) ; next }
  found
' CHANGELOG.md | sed -e '/./,$!d')"
[ -n "$NOTES" ] || { echo "CHANGELOG.md has no section for $VERSION. Add '## $VERSION · date' with what changed." >&2; exit 1; }
printf '%s\n' "$NOTES"
