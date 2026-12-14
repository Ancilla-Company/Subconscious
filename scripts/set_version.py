#!/usr/bin/env python3
"""Single source of truth for the Subconscious platform version.

The root VERSION file (X.Y.Z) is the only place to edit. This script copies it into every file that
must carry a version of its own:

  pubspec.yaml and apps/*/pubspec.yaml   version: X.Y.Z   (a +build suffix is preserved)
  engine/pyproject.toml                  version = "X.Y.Z"
  engine/src/subconscious_engine/__init__.py   __version__ = "vX.Y.Z"   (keeps its historical v prefix)
  apps/chromium_extension/manifest.json  "version": "X.Y.Z"

Usage:
  python scripts/set_version.py            stamp every file from VERSION
  python scripts/set_version.py 0.2.0      write 0.2.0 to VERSION, then stamp
  python scripts/set_version.py --check    change nothing; exit 1 if any file disagrees (used by CI)

Standard library only, so it runs anywhere (CI, a fresh checkout) without installing anything.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SEMVER = re.compile(r"^\d+\.\d+\.\d+$")


def _targets(version: str) -> list[tuple[Path, re.Pattern[str], str]]:
    """(file, pattern whose first match is replaced, replacement) for every versioned file."""
    targets: list[tuple[Path, re.Pattern[str], str]] = []
    pubspecs = [ROOT / "pubspec.yaml", *sorted((ROOT / "apps").glob("*/pubspec.yaml"))]
    for path in pubspecs:
        # Keep a "+build" suffix (apps/unified_app uses 0.1.0+1); CI overrides the build number anyway.
        targets.append((path, re.compile(r"^(version:\s*)\d+\.\d+\.\d+(\+\S+)?", re.M), rf"\g<1>{version}\g<2>"))
    targets.append((ROOT / "engine/pyproject.toml", re.compile(r'^(version\s*=\s*")[^"]*(")', re.M), rf"\g<1>{version}\g<2>"))
    targets.append((
        ROOT / "engine/src/subconscious_engine/__init__.py",
        re.compile(r'^(__version__\s*=\s*")[^"]*(")', re.M),
        rf"\g<1>v{version}\g<2>",
    ))
    targets.append((
        ROOT / "apps/chromium_extension/manifest.json",
        re.compile(r'("version"\s*:\s*")[^"]*(")'),
        rf"\g<1>{version}\g<2>",
    ))
    return targets


def main(argv: list[str]) -> int:
    check = "--check" in argv
    positional = [a for a in argv if not a.startswith("--")]
    version_file = ROOT / "VERSION"

    if positional:
        if check:
            print("Pass either a version or --check, not both.", file=sys.stderr)
            return 2
        new_version = positional[0].removeprefix("v")
        if not SEMVER.match(new_version):
            print(f"'{positional[0]}' is not X.Y.Z", file=sys.stderr)
            return 2
        version_file.write_text(new_version + "\n", encoding="utf-8")

    version = version_file.read_text(encoding="utf-8").strip()
    if not SEMVER.match(version):
        print(f"VERSION '{version}' is not X.Y.Z", file=sys.stderr)
        return 2

    problems: list[str] = []
    changed: list[str] = []
    for path, pattern, replacement in _targets(version):
        relative = path.relative_to(ROOT).as_posix()
        if not path.exists():
            problems.append(f"{relative}: file not found")
            continue
        with path.open(encoding="utf-8", newline="") as handle:  # newline="" keeps CRLF/LF exactly
            text = handle.read()
        updated, count = pattern.subn(replacement, text, count=1)
        if count == 0:
            problems.append(f"{relative}: no version field found")
        elif updated != text:
            if check:
                problems.append(f"{relative}: does not match VERSION {version} (run scripts/set_version.py)")
            else:
                with path.open("w", encoding="utf-8", newline="") as handle:
                    handle.write(updated)
                changed.append(relative)

    for problem in problems:
        print(f"::error::{problem}" if check else problem, file=sys.stderr)
    if problems:
        return 1
    if check:
        print(f"All versions match VERSION {version}.")
    else:
        print(f"VERSION {version}; updated: {', '.join(changed) if changed else 'nothing (already in sync)'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
