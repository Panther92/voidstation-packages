#!/bin/bash
# SPDX-License-Identifier: MIT
#
# ci/supersede.sh <branch-to-keep>
#
# The update check starts from main every day, so its newest pull request
# contains everything the older ones had. Closes the open pull requests of
# all other auto/update-* branches and deletes those branches (merged ones
# included), so there is exactly one update pull request at a time and none
# is merged twice.
#
# Environment: GH_TOKEN, GITHUB_REPOSITORY
set -euo pipefail
cd "$(dirname "$0")/.."

keep="${1:?branch to keep}"
: "${GITHUB_REPOSITORY:?}"
repo="$GITHUB_REPOSITORY"

while IFS= read -r b; do
	[ -n "$b" ] || continue
	[ "$b" = "$keep" ] && continue
	num="$(gh pr list --repo "$repo" --head "$b" --state open --json number --jq '.[0].number // empty' </dev/null)"
	if [ -n "$num" ]; then
		gh pr close "$num" --repo "$repo" --comment "Superseded by \`$keep\`: the update check starts from \`main\` every day, so the newer pull request contains these updates too." </dev/null
	fi
	if gh api -X DELETE "repos/$repo/git/refs/heads/$b" </dev/null >/dev/null; then
		echo "deleted $b"
	else
		echo "::warning title=Branch::could not delete $b"
	fi
done < <(git ls-remote --heads origin 'refs/heads/auto/update-*' | cut -f2 | sed 's|^refs/heads/||')
