#!/usr/bin/env python3
"""Check that every bundled dependency's license is shipped and acknowledged.

For each package in Package.resolved:
  * its license is bundled in Licenses/ and listed on the license screen
    (LicensePermissionsView.swift);
  * when the package sources are on disk (after a build or package resolve),
    the bundled license matches the package's own file, and an Apache NOTICE
    file, if the package has one, is bundled, matches and is listed too.
It also fails on files in Licenses/ that the license screen no longer shows.

A new dependency fails the check until it is added to BUNDLED_NAMES below,
its license is copied into Licenses/, and it is given an entry on the
license screen.

Usage: scripts/check-licenses.py [--checkouts DIR]
"""

from __future__ import annotations  # Python 3.9, the one macOS ships

import argparse
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "Apple Notes Exporter"
RESOLVED = PROJECT / "Apple Notes Exporter.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
LICENSES = PROJECT / "Apple Notes Exporter/Licenses"
LICENSE_VIEW = PROJECT / "Apple Notes Exporter/LicensePermissionsView.swift"

# Package identity (from Package.resolved) -> name used for its files in
# Licenses/: <name>-LICENSE.txt and, if it has one, <name>-NOTICE.txt.
BUNDLED_NAMES = {
    "combine-schedulers": "combine-schedulers",
    "eventsource": "EventSource",
    "fulldiskaccess": "FullDiskAccess",
    "sparkle": "Sparkle",
    "swift-argument-parser": "swift-argument-parser",
    "swift-atomics": "swift-atomics",
    "swift-clocks": "swift-clocks",
    "swift-collections": "swift-collections",
    "swift-concurrency-extras": "swift-concurrency-extras",
    "swift-dependencies": "swift-dependencies",
    "swift-html-to-pdf": "swift-html-to-pdf",
    "swift-log": "swift-log",
    "swift-nio": "swift-nio",
    "swift-protobuf": "SwiftProtobuf",
    "swift-sdk": "mcp-swift-sdk",
    "swift-syntax": "swift-syntax",
    "swift-system": "swift-system",
    "xctest-dynamic-overlay": "xctest-dynamic-overlay",
}

# Bundled files that are not package licenses: the app's own license and
# credited research the app's code is derived from.
NON_PACKAGE_FILES = {"GPLv3-LICENSE", "threeplanetssoftware-LICENSE"}

CHECKOUT_CANDIDATES = [
    ROOT / "build/SourcePackages/checkouts",
    PROJECT / "build/SourcePackages/checkouts",
]


def normalized(text: str) -> str:
    # Trailing whitespace and a missing final newline are not differences.
    return "\n".join(line.rstrip() for line in text.strip().splitlines())


def upstream_file(checkout: Path, prefixes: tuple) -> Path | None:
    for path in sorted(checkout.iterdir()):
        if path.is_file() and path.name.upper().startswith(prefixes):
            return path
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--checkouts", type=Path,
                        help="SourcePackages/checkouts directory (found automatically after a build)")
    args = parser.parse_args()

    errors: list[str] = []
    view = LICENSE_VIEW.read_text(encoding="utf-8")
    referenced = set(re.findall(r'"([A-Za-z0-9._-]+-(?:LICENSE|NOTICE))"', view))
    bundled = {p.stem for p in LICENSES.glob("*.txt")}

    checkouts = args.checkouts or next((c for c in CHECKOUT_CANDIDATES if c.is_dir()), None)
    if checkouts and not checkouts.is_dir():
        errors.append(f"--checkouts {checkouts} is not a directory")
        checkouts = None

    pins = json.loads(RESOLVED.read_text(encoding="utf-8"))["pins"]
    for pin in pins:
        identity = pin["identity"]
        name = BUNDLED_NAMES.get(identity)
        if name is None:
            errors.append(f"{identity}: new dependency with no license entry. Add it to BUNDLED_NAMES in "
                          f"scripts/check-licenses.py, copy its license to Licenses/, and list it on the license screen.")
            continue

        license_file = f"{name}-LICENSE"
        if license_file not in bundled:
            errors.append(f"{identity}: Licenses/{license_file}.txt is missing")
        if license_file not in referenced:
            errors.append(f"{identity}: the license screen does not list {license_file}")

        if not checkouts:
            continue
        repo = pin["location"].rstrip("/").split("/")[-1].removesuffix(".git")
        checkout = checkouts / repo
        if not checkout.is_dir():
            errors.append(f"{identity}: no checkout at {checkout}; resolve packages first")
            continue

        upstream_license = upstream_file(checkout, ("LICENSE", "LICENCE", "COPYING"))
        if upstream_license is None:
            errors.append(f"{identity}: no license file found in the package")
        elif license_file in bundled and normalized(upstream_license.read_text(encoding="utf-8")) != \
                normalized((LICENSES / f"{license_file}.txt").read_text(encoding="utf-8")):
            errors.append(f"{identity}: Licenses/{license_file}.txt differs from the package's "
                          f"{upstream_license.name}; copy the current one in")

        upstream_notice = upstream_file(checkout, ("NOTICE",))
        notice_file = f"{name}-NOTICE"
        if upstream_notice is not None:
            if notice_file not in bundled:
                errors.append(f"{identity}: the package has {upstream_notice.name}, which Apache 2.0 "
                              f"requires to ship with it; copy it to Licenses/{notice_file}.txt")
            elif normalized(upstream_notice.read_text(encoding="utf-8")) != \
                    normalized((LICENSES / f"{notice_file}.txt").read_text(encoding="utf-8")):
                errors.append(f"{identity}: Licenses/{notice_file}.txt differs from the package's {upstream_notice.name}")
            if notice_file not in referenced:
                errors.append(f"{identity}: the license screen does not show {notice_file}")

    # Files kept for packages that are gone, or that nothing on screen shows.
    expected = {f"{BUNDLED_NAMES[p['identity']]}-LICENSE" for p in pins if p["identity"] in BUNDLED_NAMES}
    expected |= {f"{BUNDLED_NAMES[p['identity']]}-NOTICE" for p in pins if p["identity"] in BUNDLED_NAMES}
    for stale in sorted(bundled - expected - NON_PACKAGE_FILES):
        errors.append(f"Licenses/{stale}.txt belongs to no resolved package; remove it and its screen entry")
    for missing in sorted(NON_PACKAGE_FILES - referenced):
        errors.append(f"the license screen does not show {missing}")
    for dangling in sorted(referenced - bundled):
        errors.append(f"the license screen lists {dangling}, but Licenses/{dangling}.txt does not exist")

    for error in errors:
        print(f"::error::{error}" if "GITHUB_ACTIONS" in os.environ else f"✗ {error}")
    if errors:
        print(f"{len(errors)} license problem(s).")
        return 1
    content = "license and NOTICE text checked against the packages" if checkouts \
        else "package sources not found, so license text was not compared"
    print(f"✓ {len(pins)} packages acknowledged; {content}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
