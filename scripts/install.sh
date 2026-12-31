#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 0 || -z "$HOME" || "$HOME" == "/" ]]; then
    echo "Usage: make install (current user only)" >&2
    exit 2
fi
/usr/bin/python3 - <<'PY'
"""Stage and verify both bundles before touching either installed copy."""
import contextlib
import datetime
import os
from pathlib import Path
import subprocess
import tempfile

home=Path(os.environ["HOME"])
if not home.is_absolute():
    raise SystemExit("Expected an absolute home directory")
targets=(home/"Applications/TileShift.app", home/"Library/Screen Savers/TileShift.saver")
backups=home/"Library/Application Support/TileShift/Backups"

def verify(bundle):
    subprocess.run(["/usr/bin/codesign","--verify","--deep","--strict","--all-architectures",bundle],check=True)

with contextlib.ExitStack() as stack:
    staged=[]
    for target in targets:
        src=Path("build")/target.name
        verify(src)
        if target.is_symlink() or target.exists() and not target.is_dir():
            raise SystemExit("Refusing a symlink or non-bundle destination")
        target.parent.mkdir(parents=True, exist_ok=True)
        work=Path(stack.enter_context(tempfile.TemporaryDirectory(prefix=".tileshift-",dir=target.parent)))
        new=work/target.name
        subprocess.run(["/usr/bin/ditto",src,new],check=True)
        verify(new)
        staged.append((new,target))
    saved=[]
    try:
        for new,target in staged:
            previous=None
            if target.exists():
                backups.mkdir(parents=True,exist_ok=True)
                stamp=datetime.datetime.now().strftime("%Y%m%d-%H%M%S.")
                previous=Path(tempfile.mkdtemp(prefix=stamp,dir=backups))/target.name
                target.rename(previous)
                print("Backup saved in",previous)
            saved.append((new,target,previous))
            new.rename(target)
            verify(target)
    except BaseException:
        for new,target,previous in reversed(saved):
            if not new.exists() and target.exists():
                target.rename(new)
            if previous and not target.exists():
                previous.rename(target)
        raise
print("Installed TileShift.app and TileShift.saver. System preferences are unchanged.")
PY
