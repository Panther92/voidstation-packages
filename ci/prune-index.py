#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
#
# ci/prune-index.py <arch>-repodata <names-file>
#
# Removes every entry from an xbps repository index whose package name is not
# listed in <names-file> (one name per line, see ci/own-packages.sh) and
# writes the index back in place, with the same compression.
#
# publish.sh fetches the published index and adds the new packages to it, so
# whatever once got into the index stays there. This drops the Void packages
# that older runs published by mistake (2026-12-04) and keeps it that way.
# The signature step runs afterwards; the files of dropped entries stay on the
# server, but no device sees them any more.
#
# Uses the zstd program for zstd-compressed indexes (xbps default).
import io
import plistlib
import subprocess
import sys
import tarfile

ZSTD_MAGIC = b"\x28\xb5\x2f\xfd"


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: ci/prune-index.py <arch>-repodata <names-file>")
    path, names_file = sys.argv[1], sys.argv[2]
    with open(names_file) as f:
        own = {line.strip() for line in f if line.strip()}
    if not own:
        sys.exit("prune-index: empty list of own packages, refusing to empty the index")

    with open(path, "rb") as f:
        raw = f.read()
    zstd = raw[:4] == ZSTD_MAGIC
    if zstd:
        raw = subprocess.run(["zstd", "-dcq"], input=raw, check=True, capture_output=True).stdout
        src = tarfile.open(fileobj=io.BytesIO(raw), mode="r:")
        mode = "w:"
    else:
        src = tarfile.open(fileobj=io.BytesIO(raw), mode="r:*")
        if raw[:2] == b"\x1f\x8b":
            mode = "w:gz"
        elif raw[:6] == b"\xfd7zXZ\x00":
            mode = "w:xz"
        elif raw[:3] == b"BZh":
            mode = "w:bz2"
        else:
            mode = "w:"

    members = [(m, src.extractfile(m).read() if m.isfile() else None) for m in src.getmembers()]
    out = io.BytesIO()
    removed = []
    with tarfile.open(fileobj=out, mode=mode, format=tarfile.PAX_FORMAT) as dst:
        for m, data in members:
            if m.name == "index.plist" and data is not None:
                index = plistlib.loads(data)
                for name in sorted(index):
                    if name not in own:
                        removed.append(index[name].get("pkgver", name))
                        del index[name]
                data = plistlib.dumps(index, fmt=plistlib.FMT_XML, sort_keys=True)
                m.size = len(data)
            dst.addfile(m, io.BytesIO(data) if data is not None else None)
    result = out.getvalue()
    if zstd:
        result = subprocess.run(["zstd", "-q", "-c", "-19"], input=result, check=True,
                                capture_output=True).stdout
    with open(path, "wb") as f:
        f.write(result)

    if removed:
        print(f"::warning title=Foreign packages dropped ({path.rsplit('/', 1)[-1]})::"
              f"{len(removed)} entries that are not ours: {' '.join(removed)}")
    else:
        print(f"{path}: only own packages, nothing to drop")


if __name__ == "__main__":
    main()
