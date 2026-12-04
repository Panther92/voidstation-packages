#!/bin/bash
# SPDX-License-Identifier: MIT
#
# ci/own-packages.sh
#
# Prints the names of all packages this repository may publish, one per
# line: every entry of srcpkgs/ (template directories and the symlinks of
# their subpackages).
#
# Everything else that xbps-src leaves in hostdir/binpkgs is a Void package
# built from source as a dependency (the pinned void-packages has a revision
# Void no longer ships as binary). Such copies must never reach our
# repository: on 2026-12-04 stale ffmpeg6, libcdio, libjxl, nss, sqlite …
# from repo.voidstation.de shadowed Void's packages and broke the ISO build
# with unresolvable shlibs.
set -euo pipefail
cd "$(dirname "$0")/.."
for e in srcpkgs/*; do
	[ -e "$e" ] || continue
	printf '%s\n' "${e#srcpkgs/}"
done
