#!/usr/bin/env python3
"""Pin one Developer ID Application identity for this checkout's personal builds."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PIN = ROOT / "Config/LocalSigning.json"
INSTALLED = Path("/Applications/Stashed.app")
IDENTITY = re.compile(r'^\s*\d+\)\s+([a-fA-F0-9]{40})\s+"Developer ID Application: .+ \(([A-Z0-9]{10})\)"\s*$')


def available(output):
    return {m[1].upper(): m[2] for line in output.splitlines() if (m := IDENTITY.fullmatch(line))}


def select(identities, requested=None):
    if requested:
        fingerprint = requested.upper()
        if fingerprint not in identities:
            raise ValueError("The selected Developer ID Application identity is unavailable.")
    elif len(identities) == 1:
        fingerprint = next(iter(identities))
    elif not identities:
        raise ValueError("No valid Developer ID Application identity with a private key was found.")
    else:
        raise ValueError("Multiple Developer ID Application identities found. Choose one with --fingerprint.")
    return {"team": identities[fingerprint], "fingerprint": fingerprint}


def read_pin(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_uid != os.getuid() or path.stat().st_mode & 0o077:
        raise ValueError("Missing or unsafe local signing configuration. Run Scripts/sign-local.py configure.")
    pin = json.loads(path.read_text())
    if (not isinstance(pin, dict) or set(pin) != {"team", "fingerprint"}
            or not all(isinstance(value, str) for value in pin.values())
            or not re.fullmatch("[A-Z0-9]{10}", pin["team"])
            or not re.fullmatch("[0-9A-F]{40}", pin["fingerprint"])):
        raise ValueError("Invalid local signing configuration.")
    return pin


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("configure").add_argument("--fingerprint")
    commands.add_parser("build")
    commands.add_parser("verify").add_argument("app", type=Path, nargs="?", default=INSTALLED)
    args = parser.parse_args()
    if os.environ.get("CI") or os.environ.get("GITHUB_ACTIONS"):
        raise ValueError("Local signing is disabled in CI.")
    os.umask(0o077)
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    if args.command != "verify":
        identities = available(subprocess.check_output(
            ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True))
        if args.command == "configure":
            pin = select(identities, args.fingerprint)
            if PIN.exists() and read_pin(PIN) != pin:
                raise ValueError("Existing signing choice differs. Review the change before removing the old pin.")
            if not PIN.exists():
                with PIN.open("x") as out:
                    json.dump(pin, out)
                    out.write("\n")
            print("Developer ID Application selected. No private key was copied.")
            return
    pin = read_pin(PIN)
    env = dict(os.environ, STASHED_TEAM_ID=pin["team"], STASHED_SIGNING_ID=pin["fingerprint"])
    if args.command == "build":
        if select(identities, pin["fingerprint"]) != pin:
            raise ValueError("Signing team changed. Build stopped.")
        derived = Path(env.get("STASHED_DERIVED", ROOT / "build/PersonalDerived")).resolve()
        env["STASHED_DERIVED"] = str(derived)
        subprocess.run(["Scripts/build-release.sh", "sign"], cwd=ROOT, env=env, check=True)
        print((derived / "validated-app.txt").read_text().strip())
    else:
        subprocess.run(["/usr/bin/xcrun", "swift", str(ROOT / "Scripts/verify-release.swift"),
                        str(args.app.resolve())], env=env, check=True)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
