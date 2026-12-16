#!/bin/sh
# Re-exports the patches: sh android-patches/export.sh <moonlight-android checkout>
# One patch per step on solinear's first-parent line: format-patch drops merge resolutions, so a plain export of
# merged lanes doesn't apply. Author emails become the placeholder.
set -e
out=$(cd "$(dirname "$0")" && pwd)
cd "$1"
export GIT_AUTHOR_NAME=solinear GIT_AUTHOR_EMAIL=noreply@example.invalid GIT_COMMITTER_NAME=solinear GIT_COMMITTER_EMAIL=noreply@example.invalid
p=$(git rev-parse 'v12.2^{commit}')
for c in $(git rev-list --reverse --first-parent v12.2..solinear); do
  p=$(git log -1 --format=%B "$c" | GIT_AUTHOR_DATE=$(git log -1 --format=%aI "$c") GIT_COMMITTER_DATE=$(git log -1 --format=%cI "$c") git commit-tree "$c^{tree}" -p "$p")
done
git diff --quiet "$p" solinear
rm -f "$out"/*.patch
git format-patch -q --binary v12.2.."$p" -o "$(cygpath -w "$out" 2>/dev/null || echo "$out")"
