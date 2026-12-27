#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""List templates whose current version is not in the published index.

    ci/unpublished.py <x86_64-repodata>

Prints the names of all templates (srcpkgs/<name>/template, no subpackage
symlinks) whose <name>-<version>_<revision> is missing from the given xbps
repository index, on one line. Nothing missing: no output.

Why: a build on main that failed, was rejected or lost its place in the
queue leaves a template on main that nobody builds again - the update check
only looks for new upstream versions. brave 1.101.68 stayed unpublished that
way for days (2026-12-23). The daily update check runs this and starts the
missing builds itself (publishing still needs the approval in "release").

Only the x86_64 index is compared: every template builds for x86_64, so
there is no archs= to interpret. Versions are read from the literal
version=/revision= lines of the templates.

Uses the zstd program for zstd-compressed indexes (xbps default).
"""
import io
import os
import plistlib
import re
import subprocess
import sys
import tarfile

ZSTD_MAGIC = b"\x28\xb5\x2f\xfd"


def published(path):
    """pkgname -> pkgver of an <arch>-repodata file."""
    with open(path, "rb") as f:
        raw = f.read()
    if raw[:4] == ZSTD_MAGIC:
        raw = subprocess.run(["zstd", "-dcq"], input=raw, check=True, capture_output=True).stdout
        src = tarfile.open(fileobj=io.BytesIO(raw), mode="r:")
    else:
        src = tarfile.open(fileobj=io.BytesIO(raw), mode="r:*")
    index = plistlib.loads(src.extractfile("index.plist").read())
    return {name: entry.get("pkgver", "") for name, entry in index.items()}


def template_pkgver(path):
    """<name>-<version>_<revision>, or None if the template is a placeholder
    or its version is not a plain literal."""
    name = os.path.basename(os.path.dirname(path))
    version = revision = None
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = re.match(r"^(version|revision)=(\S+)\s*$", line)
            if not m:
                continue
            if m.group(1) == "version" and version is None:
                version = m.group(2)
            elif m.group(1) == "revision" and revision is None:
                revision = m.group(2)
    if not version or not revision or version == "0":
        return None
    if not re.fullmatch(r"[A-Za-z0-9.+~]+", version) or not revision.isdigit():
        return None
    return f"{name}-{version}_{revision}"


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: ci/unpublished.py <x86_64-repodata>")
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "srcpkgs")
    have = published(sys.argv[1])
    if not have:
        sys.exit("unpublished: the index is empty, refusing to call everything unpublished")
    missing = []
    for name in sorted(os.listdir(root)):
        d = os.path.join(root, name)
        t = os.path.join(d, "template")
        if os.path.islink(d) or not os.path.isfile(t):
            continue
        want = template_pkgver(t)
        if want is None:
            print(f"unpublished: {name}: no plain version, skipped", file=sys.stderr)
            continue
        if have.get(name) != want:
            print(f"unpublished: {want} (online: {have.get(name) or 'nothing'})", file=sys.stderr)
            missing.append(name)
    print(" ".join(missing))


if __name__ == "__main__":
    main()
