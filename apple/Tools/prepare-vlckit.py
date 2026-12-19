#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Prepare the embedded decoder in an unsigned SamStream distribution copy.

Run before signing nested code, then sign the app. Never modify the source
package or its caches. A new upstream layout or manifest requires review.
"""

import argparse
import os
from pathlib import Path
import plistlib
import re

MANIFEST = Path(__file__).resolve().parents[1] / "Config" / "VLCKit" / "PrivacyInfo.xcprivacy"
# The pinned release contains absolute CI paths in diagnostics and configure
# strings. Keep every string's length and the Mach-O layout unchanged.
CI_ROOT = re.compile(rb"/Users/[\w.-]+/builds/[\w.-]+/\d+/videolan/VLCKit/")


def distribution_copy(app: Path) -> None:
    app = app.resolve(strict=True)
    if app.name != "SamStream.app":
        raise ValueError("Expected a SamStream.app distribution copy")
    mac = (app / "Contents").is_dir()
    contents = app / "Contents" if mac else app
    framework = contents / "Frameworks" / "VLCKit.framework"
    binary = (framework / "VLCKit").resolve(strict=True)
    resources = (framework / "Resources" if mac else framework).resolve(strict=True)
    if app not in binary.parents or app not in resources.parents or binary.stat().st_nlink != 1:
        raise ValueError("Only a private, embedded copy may be prepared")
    if plistlib.loads((contents / "Info.plist").read_bytes()).get("CFBundleExecutable") != "SamStream":
        raise ValueError("Unexpected app executable")
    if plistlib.loads((resources / "Info.plist").read_bytes()).get("CFBundleIdentifier") != "org.videolan.vlckit":
        raise ValueError("Unexpected framework")
    manifest = resources / "PrivacyInfo.xcprivacy"
    if os.path.lexists(manifest):
        raise ValueError("Review the existing framework privacy manifest")
    data = binary.read_bytes()
    normalized, count = CI_ROOT.subn(lambda match: b"@videolan".ljust(len(match[0]) - 1, b"_") + b"/", data)
    if not count or len(data) != len(normalized) or b"/Users/" in normalized or b"/Volumes/" in normalized:
        raise ValueError("Review the framework build paths before distributing")
    privacy = MANIFEST.read_bytes()
    plistlib.loads(privacy)
    binary.write_bytes(normalized)
    manifest.write_bytes(privacy)
    print(f"Prepared VLCKit with privacy manifest and {count} normalized build paths. Sign before use.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    distribution_copy(parser.parse_args().app)
