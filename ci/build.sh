#!/bin/bash
# SPDX-License-Identifier: MIT
#
# ci/build.sh <workdir> <arch> <pkg>...
#
# Runs inside the Void container as the unprivileged user 'builder'.
# Bootstraps a masterdir for <arch> (x86_64 or i686, both run natively on an
# x86_64 kernel) and builds the given templates in dependency order.
# Templates that are not available for <arch> (archs=) are skipped.
# A failed template does not stop the others; the job fails at the end,
# so nothing half-built gets published.
#
# Result: <workdir>/publish/*.xbps (only our own packages, ci/own-packages.sh)
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"   # before cd: $0 may be relative
work="${1:?workdir}" arch="${2:?arch}"
shift 2
cd "$work"

md="masterdir-$arch"
src() { ./xbps-src -m "$md" -A "$arch" "$@"; }

if [ ! -x "$md/usr/bin/xbps-install" ]; then
	src binary-bootstrap
fi

mapfile -t order < <(src sort-dependencies "$@")
echo "build order ($arch): ${order[*]}"

available() {   # templates without archs= build everywhere
	grep -q '^archs=' "srcpkgs/$1/template" || return 0
	src show-avail "$1" >/dev/null 2>&1
}

mkdir -p logs
built=() skipped=() failed=()
for pkg in "${order[@]}"; do
	if ! available "$pkg"; then
		skipped+=("$pkg")
		echo "::notice title=$pkg::not available for $arch (archs=), skipped"
		continue
	fi
	echo "::group::$pkg ($arch)"
	rc=0
	src -j"$(nproc)" pkg "$pkg" > >(tee "logs/$pkg.log") 2>&1 || rc=$?
	echo "::endgroup::"
	# xbps-src: 1 = error; other non-zero codes mean "nothing to do"
	if [ "$rc" = 1 ]; then
		failed+=("$pkg")
		bash "$here/ci/annotate.sh" "$pkg ($arch) failed" "logs/$pkg.log"
		continue
	elif [ "$rc" != 0 ]; then
		echo "::warning title=$pkg::xbps-src exited with $rc for $arch"
	fi
	built+=("$pkg")
done

# The packages this repository may publish (ci/own-packages.sh). Everything
# else in hostdir/binpkgs is a Void package that xbps-src built from source
# as a dependency; it is neither checked nor published.
declare -A own=()
while IFS= read -r name; do own["$name"]=1; done < <(bash "$here/ci/own-packages.sh")
is_own() { [ -n "${own[$1]:-}" ]; }

# Every package of ours with programs or shared libraries must depend on
# something (at least glibc, found by xbps-src's shlib scan). vs-chdman_1 came
# out with no run-time dependency at all and failed on a device (2026-11-14).
# Void's own packages are not our business: mesa-vaapi, built from source as a
# dependency of brave, comes out of Void's template without any run-time
# dependency and failed the job although it is never published (2026-12-23).
rdeps_check() {
	local repo="$PWD/hostdir/binpkgs" f pv name files deps n=0
	for f in "$repo"/*."$arch".xbps "$repo"/*.noarch.xbps; do
		[ -e "$f" ] || continue
		pv="${f##*/}"; pv="${pv%.*.xbps}"
		name="$(xbps-uhelper getpkgname "$pv")" || continue
		is_own "$name" || continue
		files="$(XBPS_ARCH="$arch" xbps-query -i --repository="$repo" -R -f "$name" 2>/dev/null |
			sed 's/ -> .*//' | grep -E '^/usr/(s?bin|libexec)/|\.so(\.[0-9]+)*$' || true)"
		[ -n "$files" ] || continue
		n=$((n + 1))
		deps="$(XBPS_ARCH="$arch" xbps-query -i --repository="$repo" -R -x "$name" 2>/dev/null || true)"
		if [ -z "$deps" ]; then
			echo "::error title=$name ($arch)::no run-time dependencies, although it ships $(echo "$files" | head -1) and more – shlib scan found nothing"
			failed+=("$name")
		fi
	done
	# visible without login (annotation), so the check itself can be seen working
	echo "::notice title=rdeps ($arch)::$n package(s) with programs or libraries checked"
}
rdeps_check

# Only our own packages leave the job (upload path: <workdir>/publish).
# Void packages that xbps-src built from source as dependencies stay behind
# (see ci/own-packages.sh, 2026-12-04).
rm -rf publish
mkdir -p publish
foreign=()
for f in hostdir/binpkgs/*.xbps; do
	[ -e "$f" ] || continue
	pv="${f##*/}"; pv="${pv%.*.xbps}"
	name="$(xbps-uhelper getpkgname "$pv")" || continue
	if is_own "$name"; then
		cp "$f" publish/
	else
		foreign+=("$pv")
	fi
done
if [ ${#foreign[@]} -gt 0 ]; then
	echo "::warning title=Void packages built from source ($arch)::not published: ${foreign[*]} – the void-packages pin is behind Void's binaries (ci/bump-void-packages.sh)"
fi
# The list tells the workflow that the pin is stale (uploaded as artifact
# "foreign-…", read by ci/followup.sh, which bumps the pin of an update
# pull request by itself). No file when nothing was built from source.
rm -f foreign.txt
if [ ${#foreign[@]} -gt 0 ]; then
	printf '%s\n' "${foreign[@]}" > foreign.txt
fi

echo "built: ${built[*]:-none}"
echo "skipped: ${skipped[*]:-none}"
echo "failed: ${failed[*]:-none}"
ls -l publish/*.xbps 2>/dev/null || echo "no packages to publish"
# keep going over all templates of the group, fail at the end: one run shows
# every broken template (and every checksum to fill in) at once
[ ${#failed[@]} = 0 ]
