"""Show test progress and public source locations, never raw logs or failed values."""
from pathlib import Path
import re
import sys

sources = {p.name for base in ("App", "Tests", "Scripts", "Packages", "BankHelper")
           for p in Path(base).rglob("*.swift") if re.fullmatch(r"[a-zA-Z0-9+_-]+\.swift", p.name)}
packages = {p.name for p in Path("Packages").glob("Finance*") if p.is_dir()}
seen = set()
for raw in sys.stdin:
    line = raw.rstrip()
    if line.startswith("==> swift test ") and line.split()[-1] in packages:
        print("Testing", line.split()[-1], flush=True)
    elif line in {"==> Vision inference tests run on the release Mac", "==> design check", "==> workspace lock checks", "==> Insights chart rendering", "All checks passed."}:
        print(line, flush=True)
    elif line.startswith("==> xcodebuild test"):
        print("Testing Stashed in Xcode", flush=True)
    elif "error:" in line or "✘" in line or "failed" in line.lower():
        for name, number in re.findall(r"([A-Za-z0-9+_-]+\.swift):(\d{1,6})", line):
            if name in sources and (name, number) not in seen:
                print(f"Check failed at {name}:{number}", flush=True)
                seen.add((name, number))
        for phrase in ("no space left", "permission denied", "timed out", "could not resolve",
                       "failed to clone", "checksum", "unable to find a destination",
                       "no such module", "metal toolchain", "out of memory", "failed to build"):
            if phrase in line.lower() and phrase not in seen:
                print("Diagnostic category:", phrase, flush=True)
                seen.add(phrase)
