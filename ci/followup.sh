#!/bin/bash
# SPDX-License-Identifier: MIT
#
# ci/followup.sh <foreign-dir>
#
# Last job of the test build of an update pull request (branch
# auto/update-…, opened as draft by the update check). Decides what happens
# to it, so nobody has to read a red run and nobody merges one by accident:
#
#   1. Void packages were built from source (<foreign-dir>/**/foreign.txt,
#      written by ci/build.sh) and the branch still has main's void-packages
#      pin: the pin is stale. Bump it on the branch and build everything
#      again. Once per pull request - afterwards the pins differ.
#   2. The test build passed: mark the pull request ready, merge it and start
#      the build on main (a merge with the workflow token starts none).
#      Publishing still waits for the approval in the environment "release".
#      Not while another build on main is running or waiting: only one
#      build may be outstanding there, or queued runs push each other out.
#      The pull request then stays open; tomorrow's update check replaces it.
#   3. The test build failed: leave the draft open with a comment.
#
# Environment: GH_TOKEN, GITHUB_REPOSITORY, BRANCH (auto/update-…),
#              SHA (commit this run built), BUILD (result of the build jobs)
set -euo pipefail
cd "$(dirname "$0")/.."

dir="${1:?foreign dir}"
: "${BRANCH:?}" "${SHA:?}" "${BUILD:?}" "${GITHUB_REPOSITORY:?}"
repo="$GITHUB_REPOSITORY"

pin_of() { git show "$1:ci/void-packages.ref" | grep -Ev '^\s*(#|$)' | head -n1; }
say() {
	echo "$*"
	if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$*" >> "$GITHUB_STEP_SUMMARY"; fi
}

pr="$(gh pr list --repo "$repo" --head "$BRANCH" --state open \
	--json number,headRefOid --jq '.[0] | select(.) | "\(.number) \(.headRefOid)"' </dev/null)"
if [ -z "$pr" ]; then
	say "No open pull request for $BRANCH (closed or replaced): nothing to do."
	exit 0
fi
read -r num head <<< "$pr"
if [ "$head" != "$SHA" ]; then
	say "#$num is at ${head:0:7}, this run built ${SHA:0:7}: left to the newer run."
	exit 0
fi

stale=""
if [ -d "$dir" ]; then
	stale="$(find "$dir" -type f -name foreign.txt -exec cat {} + | sort -u | xargs)"
fi
git fetch -q origin main
main_pin="$(pin_of origin/main)"
my_pin="$(pin_of HEAD)"

# --- 1: stale pin ----------------------------------------------------------
if [ -n "$stale" ] && [ "$my_pin" = "$main_pin" ]; then
	bash ci/bump-void-packages.sh
	if git diff --quiet -- ci/void-packages.ref; then
		say "Void packages were built from source, but the pin is already void-packages master: nothing to bump."
	else
		new="$(grep -Ev '^\s*(#|$)' ci/void-packages.ref | head -n1)"
		n="$(wc -w <<< "$stale")"
		git config user.name "github-actions[bot]"
		git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
		git add ci/void-packages.ref
		git commit -qm "ci: bump void-packages to ${new:0:7}" \
			-m "Automated (ci/followup.sh): the test build had to build $n Void package(s) from source, so the pin was behind Void's binaries."
		git push -q origin "HEAD:refs/heads/$BRANCH"
		gh pr comment "$num" --repo "$repo" --body "The test build had to build $n Void package(s) from source – the void-packages pin was behind Void's binaries. Bumped it to \`${new:0:7}\` on this branch; everything is being built again." </dev/null
		gh workflow run build.yml --repo "$repo" --ref "$BRANCH" -f packages=branch -f publish=false </dev/null
		say "Stale pin: bumped to ${new:0:7} on $BRANCH, full test build started."
		exit 0
	fi
fi

# --- 3: failed -------------------------------------------------------------
if [ "$BUILD" != success ]; then
	gh pr comment "$num" --repo "$repo" --body "The test build did not pass (\`$BUILD\`). This pull request stays a draft; the annotations of the run show the end of the failing log. The next update check opens a fresh one." </dev/null
	say "Test build $BUILD: #$num stays open as draft."
	exit 0
fi

# --- 2: passed -------------------------------------------------------------
busy="$(gh run list --repo "$repo" --workflow build.yml --branch main --limit 30 \
	--json status --jq '[.[] | select(.status != "completed")] | length' </dev/null)"
if [ "$busy" != 0 ]; then
	gh pr comment "$num" --repo "$repo" --body "The test build passed, but a build on \`main\` is still running or waiting for approval. Not merged, so the builds on \`main\` do not push each other out of the queue; the next update check picks these updates up again." </dev/null
	say "Test build passed, but main has $busy unfinished build(s): #$num not merged."
	exit 0
fi

before="$(git rev-parse origin/main)"
gh pr ready "$num" --repo "$repo" </dev/null
gh api -X PUT "repos/$repo/pulls/$num/merge" -f merge_method=merge -f sha="$SHA" --jq .message </dev/null
git fetch -q origin main
after="$(git rev-parse origin/main)"
if [ "$after" = "$before" ]; then
	echo "::error title=Merge::#$num reported as merged, but main did not move"
	exit 1
fi
if git diff --quiet "$before" "$after" -- ci/void-packages.ref; then
	want="$(bash ci/changed.sh diff "$before" "$after" | xargs)"
else
	want=all
fi
if [ -n "$want" ]; then
	gh workflow run build.yml --repo "$repo" --ref main -f packages="$want" -f publish=true </dev/null
	say "#$num merged (${after:0:7}); build on main started for: $want. Publishing waits for the approval in \"release\"."
else
	say "#$num merged (${after:0:7}); no template changed, nothing to build."
fi
gh api -X DELETE "repos/$repo/git/refs/heads/$BRANCH" </dev/null >/dev/null ||
	echo "::warning title=Branch::could not delete $BRANCH"
