#!/usr/bin/env python3
"""Maintain a dedicated public Stashed download bucket. Verification is the default."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FILES = ("Stashed.zip.sha256", "Stashed.zip")
PROFILE = "stashed-r2"


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def destination(version, build, account, bucket, domain):
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) and re.fullmatch(r"[1-9][0-9]*", build),
            "Expected a semantic version and a positive build number.")
    require(re.fullmatch("[a-f0-9]{32}", account), "Invalid R2 account ID.")
    require(re.fullmatch(r"[a-z0-9][a-z0-9-]{1,61}[a-z0-9]", bucket), "Invalid bucket.")
    require(len(domain) <= 253 and "." in domain and all(re.fullmatch(
        "[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part) for part in domain.split("."))
        and domain.split(".")[-1].isalpha() and not domain.endswith((".r2.dev", ".cloudflarestorage.com")),
        "Use a custom DNS hostname without a scheme, path or port.")
    return f"https://{account}.r2.cloudflarestorage.com", f"v{version}/{build}/", f"https://{domain}/"


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def verify_source():
    require(not os.getenv("CI") and not os.getenv("GITHUB_ACTIONS") and git("branch", "--show-current") == "main"
            and not git("status", "--porcelain"), "Use a clean main checkout on the signing Mac.")
    return git("rev-parse", "HEAD")


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as data:
        for block in iter(lambda: data.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def upload(endpoint, bucket, key, file):
    require(file.name in FILES and key.endswith("/" + file.name), "Unknown release file.")
    # Never inherit AWS keys, session tokens, alternate endpoints or project credentials.
    env = {k: os.environ[k] for k in ("HOME", "PATH", "TMPDIR") if k in os.environ}
    env.update(AWS_CONFIG_FILE="/dev/null", AWS_EC2_METADATA_DISABLED="true", AWS_REQUEST_CHECKSUM_CALCULATION="when_required")
    args = ["aws", "--no-cli-pager", "--profile", PROFILE, "--endpoint-url", endpoint, "--region", "auto",
            "s3api", "put-object", "--bucket", bucket, "--key", key, "--body", str(file), "--if-none-match", "*",
            "--cache-control", "public, max-age=31536000, immutable",
            "--content-type", "application/zip" if file.name.endswith(".zip") else "text/plain"]
    return subprocess.run(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def check_public(url, file):
    # An interrupted publish may resume only when existing bytes are identical.
    with tempfile.TemporaryDirectory() as directory:
        remote = Path(directory) / "check"
        code = subprocess.check_output(["/usr/bin/curl", "-q", "--proto", "=https", "--silent", "--retry", "2",
                                        "--max-time", "180", "--max-filesize", str(file.stat().st_size),
                                        "--output", str(remote), "--write-out", "%{http_code}", url])
        require(code == b"200" and digest(remote) == digest(file), "Public copy missing or mismatched. Stop and inspect the bucket.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("version", "build", "account", "bucket", "domain"):
        parser.add_argument(name)
    parser.add_argument("--publish", action="store_true", help="Run local CI and upload only the verified ZIP and checksum.")
    args = parser.parse_args()
    os.chdir(ROOT)
    endpoint, prefix, origin = destination(args.version, args.build, args.account, args.bucket, args.domain)
    revision = verify_source()
    directory = ROOT / "build" / "distribution" / f"{args.version}-{args.build}"
    require(not directory.is_symlink() and all((directory / name).is_file() and not (directory / name).is_symlink()
            for name in FILES + ("source.commit",)), "Missing local distribution.")
    require((directory / "source.commit").read_text().strip() == revision, "Build the current commit first.")
    with tempfile.TemporaryDirectory() as folder:
        paths = [Path(shutil.copyfile(directory / name, Path(folder) / name)) for name in FILES]
        checksum, archive = paths
        sha = digest(archive)
        require(checksum.read_bytes() == f"{sha}  Stashed.zip\n".encode(), "Invalid checksum.")
        subprocess.run(["Scripts/verify-download.sh", str(archive), args.version, sha], check=True,
                       env=dict(os.environ, STASHED_EXPECTED_BUILD=args.build))
        if not args.publish:
            print("Verified locally. No upload requested.")
            return
        subprocess.run(["Scripts/ci.sh"], check=True)
        subprocess.run(["gitleaks", "git", "--redact=100", "--no-banner", "--log-opts=--all", "."], check=True)
        require(verify_source() == revision, "Checkout changed during verification.")
        for file in paths:
            key = prefix + file.name
            if not upload(endpoint, args.bucket, key, file):
                print("Upload did not complete. Checking for an identical existing file.")
            check_public(origin + key, file)
        print(origin + prefix + archive.name, sha)


if __name__ == "__main__":
    main()
