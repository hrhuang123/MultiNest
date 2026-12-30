"""Check files Git would include and the identifiers needed for upgrades."""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def candidates():
    data = subprocess.check_output(
        ["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT
    )
    return [Path(p.decode()) for p in data.split(b"\0") if p]


def check(files):
    errors = []
    forbidden = {
        "password", "local.properties", "key.properties", "localsigning.xcconfig",
        "cookies", "cookies.binarycookies", "login data", "credentials.json",
    }
    tokens = re.compile(
        rb"-----BEGIN [A-Z ]*PRIVATE KEY-----|github_pat_[a-zA-Z0-9_]{40,}"
        rb"|gh[pousr]_[a-zA-Z0-9]{30,}|/Us" rb"ers/[^/\s]+/|DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}\b"
    )
    for path in files:
        src = ROOT / path
        if src.is_symlink() or not src.is_file():
            errors.append(f"Not a regular source file: {path}")
            continue
        if (path.name.lower() in forbidden or path.name.startswith(".env")
                or path.suffix.lower() in {
                    ".p12", ".pfx", ".jks", ".key", ".pem", ".p8", ".keystore",
                    ".mobileprovision", ".provisionprofile", ".sqlite", ".db", ".har",
                } or path.parts[0] in {"build", "dist", "Profiles"}):
            errors.append(f"Private or generated file: {path}")
        elif tokens.search(src.read_bytes()):
            errors.append(f"Check for local identifiers or credentials: {path}")

    # Renaming these values may orphan profiles. Review migrations before changing.
    stable = {
        "macos/Runner/Configs/AppInfo.xcconfig": ["PRODUCT_BUNDLE_IDENTIFIER = com.muse.manager.museManager\n"],
        "ios/Runner.xcodeproj/project.pbxproj": ["PRODUCT_BUNDLE_IDENTIFIER = com.muse.manager.museManager;"],
        "android/app/build.gradle.kts": ['applicationId = "com.muse.manager.muse_manager"'],
        "windows/runner/Runner.rc": ['"CompanyName", "com.muse.manager"', '"ProductName", "muse_manager"'],
        "lib/workspace.dart": ["'multinest.workspace.v2'", "'workspace'"],
        "lib/browser.dart": ["'$root/Profiles/$id'"],
    }
    for name, markers in stable.items():
        if not all(marker in (ROOT / name).read_text() for marker in markers):
            errors.append(f"Check storage identity before release: {name}")
    if errors:
        sys.exit("\n".join(errors))
    print(f"Checked {len(files)} Git candidate files and profile identifiers.")


if __name__ == "__main__":
    check(candidates())
