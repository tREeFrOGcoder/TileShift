#!/usr/bin/env python3
"""Make a deterministic source-only snapshot. Never traverse a Git worktree."""
import os
import re
import stat
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILES = (
    ".gitignore", "LICENSE", "Makefile", "README.md", "README.zh-CN.md",
    "Sources/Shared/PhotoLibrary.swift",
    "Sources/TileShiftHost/Albums.swift", "Sources/TileShiftHost/Installer.swift",
    "Sources/TileShiftHost/LibraryActions.swift", "Sources/TileShiftHost/Playback.swift",
    "Sources/TileShiftHost/Studio.swift", "Sources/TileShiftHost/StudioChecks.swift",
    "Sources/TileShiftHost/Info.plist", "Sources/TileShiftHost/main.swift",
    "Sources/TileShiftSaver/ConfigureSheetController.swift",
    "Sources/TileShiftSaver/ImagePipeline.swift",
    "Sources/TileShiftSaver/Info.plist",
    "Sources/TileShiftSaver/LayoutChoreographer.swift",
    "Sources/TileShiftSaver/PhotoScanner.swift",
    "Sources/TileShiftSaver/TileShiftConfig.swift",
    "Sources/TileShiftSaver/TileShiftView.swift",
    "Tools/Profile/main.swift", "Tools/Artwork/main.swift", "Tools/DetailProbe/main.swift", "Tests/Library/main.swift",
    "Tests/main.swift", "Tests/Services/main.swift", "Tests/Layout/main.swift",
    "Tests/release.sh", "scripts/install.sh", "scripts/package.py",
)
# Deliberately narrow guardrails. Public snapshots still need human review.
PATTERNS = (
    r"/Users/" r"[^/ \n]+/", r"\b(?:DSC|IMG_?)\d{4,}\b",
    r"[\w.+-]+@[\w.-]+\.[a-zA-Z]{2,}",
    r"-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----", r"\bgh[pousr]_[a-zA-Z0-9]{30,}",
)


def collect():
    for rel in FILES:
        path = ROOT / rel
        if path.resolve() != path or not path.is_file():
            raise SystemExit(f"Expected a regular source file: {rel}")
        data = path.read_bytes()
        text = data.decode("utf-8")
        if "\0" in text or any(re.search(p, text, re.I) for p in PATTERNS):
            raise SystemExit(f"Review potential private material in {rel}")
        yield rel, data


def main():
    inputs = list(collect())
    out = ROOT / "dist"
    if out.is_symlink():
        raise SystemExit("Refusing a linked output directory")
    out.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as folder:
        temp = Path(folder) / "TileShift-source.zip"
        with zipfile.ZipFile(temp, "w") as z:
            for rel, data in inputs:
                entry = zipfile.ZipInfo("TileShift/" + rel)
                entry.create_system = 3
                mode = 0o755 if rel.endswith((".sh", ".py")) else 0o644
                entry.external_attr = (stat.S_IFREG | mode) << 16
                z.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED)
        with zipfile.ZipFile(temp) as z:
            if z.testzip() is not None or len(z.infolist()) != len(FILES):
                raise SystemExit("Archive verification failed")
        os.replace(temp, out / temp.name)
    print(f"dist/TileShift-source.zip · {len(FILES)} allowlisted text files")


if __name__ == "__main__":
    main()
