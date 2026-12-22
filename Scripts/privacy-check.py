#!/usr/bin/env python3
"""Check private source paths or a built app without logging suspect paths or content."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "Scripts/release-files.txt"
FRAMEWORK = "Contents/Frameworks/SQLCipher.framework/"
BANK_CONTENTS = "Contents/XPCServices/StashedBankHelper.xpc/Contents/"
BANK_EXECUTABLE = BANK_CONTENTS + "MacOS/StashedBankHelper"
LINKS = {FRAMEWORK + name: dest for name, dest in {
    "Resources": "Versions/Current/Resources", "SQLCipher": "Versions/Current/SQLCipher",
    "Versions/Current": "A"}.items()}
SIGNATURES = {p + "_CodeSignature/CodeResources" for p in (
    "Contents/", "Contents/PlugIns/SafariWebExtension.appex/Contents/",
    "Contents/PlugIns/StashedWidget.appex/Contents/", BANK_CONTENTS, "Contents/XPCServices/StashedModelHelper.xpc/Contents/", FRAMEWORK + "Versions/A/")}
RESOURCES = {
    "Contents/Resources/Docling/": ROOT / "Tools/Docling",
    "Contents/PlugIns/SafariWebExtension.appex/Contents/Resources/": ROOT / "Extensions/SafariWebExtension/Resources",
    "Contents/Resources/FinanceStorage_FinanceStorage.bundle/Contents/Resources/Notices/":
        ROOT / "Packages/FinanceStorage/Sources/FinanceStorage/Notices",
}
SECRET = re.compile(rb"-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----|(?:gh[pousr]_|github_pat_|sk-ant-)[A-Za-z0-9_-]{30,}|AKIA[A-Z0-9]{16}|https?://[^/\s:@]+:[^/\s@]+@")
# Keep legacy provider credentials out of both source and shipped builds.
# Do not join unrelated binary strings across NULs.
MODEL_KEY = re.compile(rb"sk-(?:proj|ant|admin|svcacct)-[A-Za-z0-9_-]{20,}|(?<![A-Za-z0-9_])sk-[A-Za-z0-9_-]{29,}")
MODEL_SETTING = re.compile(rb"""(?ix)
    \b(?:OPENAI|ANTHROPIC)[_-]API[_-]KEY\b
  | \b(?:openai|anthropic)(?:api)?key["']?\s*(?::\s*string\??\s*)?
    (?:[:=]\s*["']?|</key>\s*<string>)[a-z0-9_-]{20,}
""")
WIDE_MODEL_KEY = re.compile(rb"s\0k\0-\0(?:[A-Za-z0-9_-]\0){29,}|\0s\0k\0-(?:\0[A-Za-z0-9_-]){29,}")
# OAuth field names, scopes, model IDs and public client IDs are part of
# legitimate app code. Look for literal credentials, including copied HTTP
# headers and response bodies, rather than rejecting those identifiers.
OAUTH_TOKEN = re.compile(rb"""
    eyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{16,}
  | (?<![A-Za-z0-9_])(?:oai[-_])?rt[-_][A-Za-z0-9_-]{24,}
""", re.X)
OAUTH_FIELD = rb"""(?:
    (?:(?:openai|chatgpt)[_-]?)?(?:oauth[_-]?)?(?:access|refresh|id)[_-]?token
  | (?:openai|chatgpt|oauth)(?:[_-]?oauth)?[_-]?(?:token|client[_-]?secret)
)"""
OAUTH_LITERAL = re.compile(rb"""(?ix)
    (?:
        (?<![a-z0-9])""" + OAUTH_FIELD + rb"""(?:\\?["'])?\s*(?::\s*string\??\s*)?
        (?:[:=]\s*(?:\\?["'])?|</key>\s*<string>|%3d)
      | \bbearer[ \t]+
    )
    [a-z0-9_+./~-]{24,}={0,2}(?![a-z0-9_.(])
""")
# One contiguous UTF-16 run in either byte order. Avoid turning an executable's
# unrelated NUL-terminated string constants into a token assignment.
WIDE_OAUTH_MARKER = re.compile(rb"(?i)e\0y\0j|r\0t\0[-_]|t\0o\0k\0e\0n|b\0e\0a\0r\0e\0r|s\0e\0c\0r\0e\0t")
WIDE_ASCII = re.compile(rb"[\t\r\n -~](?:\0[\t\r\n -~]){22,}")
PRIVATE = re.compile(r"(^|/)(keyring\.json[^/]*|\.env[^/]*|brag-output[^/]*|[^/]*\.(?:db|sqlite\d*|stashed\w*|stashed-extract|keychain\w*|pem|key|p8|p12|cer|mobileprovision|provisionprofile|xcresult|xcarchive|app|log|ofx|qfx|qif|csv|tsv|xlsx?|ips|crash|xcactivitylog|pdf|zip|dmg|mov|mp4|jpg|jpeg|heic|png))($|[-/.])", re.I)
# Reviewed synthetic fixtures and design studies are excluded from the app bundle.
FIXTURES = {
    "Packages/FinanceStorage/Tests/FinanceStorageTests/Fixtures/ledger-v1.sqlite",
    "UITests/Fixtures/docling-checking.pdf", "UITests/Fixtures/docling-checking.stashed-extract",
} | {"Packages/FinanceIntegrations/Tests/FinanceIntegrationsTests/Fixtures/" + f for f in (
    "november.pdf", "september.csv", "october.xlsx", "serial-dates.xlsx", "worksheet-dtd.xlsx",
    "worksheet-title-limit.xlsx", "worksheet-title-too-long.xlsx")}
# Only the reviewed decorative renders of the prototype SVGs may use these paths.
PULSE_ART = {
    "Resources/Assets.xcassets/PulseDining.imageset/light.png": "b664aa9df997dc9b58e2eb1a7f2d5bafbc4d70f063ea22e985947bb9cf8261d8",
    "Resources/Assets.xcassets/PulseJourney.imageset/dark.png": "2828c3ac421ec085370ebdfb26982ec9021d2be8ae2a52ba82d51014b3eabd13",
    "Resources/Assets.xcassets/PulseJourney.imageset/light.png": "3b1af8c1fc02a018f4205f077512c5f42c967ce6529b3f0fd155d79add2e162d",
    "Resources/Assets.xcassets/PulseVista.imageset/dark.png": "287f115ed2114467bac5005a19ff4e6ba683437ee0a03865618991dc8a0cb701",
    "Resources/Assets.xcassets/PulseVista.imageset/light.png": "90aed804b9a7e0c5de22365198d9a3d2a9a203d319e32d186c58594f92484f6b"
}

ART = re.compile(r"(?:Design/Mockups/(?:Balance-study|Cash-explorer|Combined-overview|Overview|Spending-study)|Resources/Assets\.xcassets/AppIcon\.appiconset/Stashed-\d+@[12]x|Extensions/SafariWebExtension/Resources/icon-(?:48|96|128))\.png")


# Plaid is configured by each developer at runtime. Neither build variables
# nor literal credentials belong in source, resources or a release executable.
# Request header *names* (PLAID-CLIENT-ID, PLAID-SECRET) are legitimate.
PLAID = re.compile(rb"""(?ix)
    (?:access|public|link|processor|asset-report)-(?:production|development|sandbox)-[a-z0-9_-]{20,}
  | (?:RELAY_CLIENT_(?:ID|SECRET)|STASHED_PLAID_(?:BEARER|KEY))["']?\s*[:=]\s*["']?[a-z0-9_-]{16,}
  | plaid_(?:(?:sandbox|development|production)_)?(?:client_id|secret|api_key|access_token|link_token|public_token)
  | plaid[-_]?(?:client[-_]?id|secret|api[-_]?key|access[-_]?token)
    (?:["']?\s*[:=]\s*["']?|</key>\s*<string>)[a-z0-9_-]{4,}
  | (?:client[-_]?id|secret)["']?\s*[:=]\s*["'][a-z0-9_-]{20,}["']
  | \b(?:client_?id|secret|access_?token|link_?token)\s*:\s*String\??\s*=\s*["'][a-z0-9_-]{20,}["']
  | PlaidConnection\s*\(\s*clientID\s*:\s*["'][^"'\r\n]+["']
  | setValue\(\s*"[^"\r\n]+"\s*,\s*forHTTPHeaderField:\s*"PLAID-(?:CLIENT-ID|SECRET)"
""")

BANK_ENDPOINTS = {
    b"/investments/holdings/get", b"/investments/transactions/get", b"/liabilities/get",
    b"/link/token/create", b"/link/token/get", b"/item/public_token/exchange",
    b"/item/get", b"/transactions/refresh", b"/accounts/get", b"/institutions/get_by_id", b"/transactions/sync", b"/item/remove",
}
# These stand-alone development tools are never packaged with the Mac app.
DIRECT_TOOLS = {
    "Scripts/privacy-check.py", "Scripts/test-privacy.py",
    "Tools/Plaid/server.py", "Tools/Plaid/manage.py", "Tools/Plaid/test_server.py", "Tools/Plaid/README.md",
}
CALLBACK_FILES = {
    "Packages/FinanceCloud/Sources/FinanceCloud/ChatGPTCallback.swift",
    "Packages/FinanceCloud/Sources/FinanceCloud/ChatGPTSignIn.swift",
    "Packages/FinanceCloud/Tests/FinanceCloudTests/ChatGPTSignInTests.swift",
}
LOOPBACK_CALLBACK = re.compile(rb"""/auth/callback(?=$|[?"'\x00\s])""")
UNSUPPORTED_API = re.compile(
    rb"/(?:transfer|bank_transfer|payment_initiation|payments|investments|auth|signal|processor|wallet|"
    rb"identity|liabilities|income|recurring_transactions|statements|assets|asset_report)/[a-z_]+")
ONLY_TRANSACTIONS = re.compile(rb'"products"\s*:\s*\[\s*"transactions"\s*\]')


class Rejected(Exception):
    pass


def require(ok, reason):
    if not ok:
        raise Rejected(reason)


def check_model_keys(data):
    require(not MODEL_KEY.search(data) and not MODEL_SETTING.search(data), "model credential or build setting")
    if b"\0" in data:
        require(not WIDE_MODEL_KEY.search(data), "model credential")
        if re.search(rb"(?i)k\0e\0y", data):
            require(not MODEL_SETTING.search(data.replace(b"\0", b"")), "model credential or build setting")
    check_oauth(data)


def check_oauth(data):
    def check_literals(content):
        require(not OAUTH_TOKEN.search(content) and not OAUTH_LITERAL.search(content), "OAuth credential")

    check_literals(data)
    if b"\0" in data and WIDE_OAUTH_MARKER.search(data):
        for match in WIDE_ASCII.finditer(data):
            check_literals(match.group()[::2])
    # Xcode can compile a plist to a binary object table, separating an opaque
    # value from its key. Inspect pairs as well as the raw bytes.
    if data.startswith(b"bplist00"):
        try:
            pending = [plistlib.loads(data)]
        except (ValueError, OverflowError, RecursionError, plistlib.InvalidFileException):
            raise Rejected("unreadable property list") from None
        seen = set()
        while pending:
            value = pending.pop()
            if id(value) in seen:
                continue
            seen.add(id(value))
            if isinstance(value, dict):
                for key, item in value.items():
                    if isinstance(item, str):
                        check_literals((str(key) + "=" + item).encode())
                    elif isinstance(item, bytes):
                        check_literals(str(key).encode() + b"=" + item)
                    elif isinstance(item, (dict, list)):
                        pending.append(item)
            elif isinstance(value, list):
                pending.extend(value)


def check_plaid(data):
    # Also handle UTF-16 strings in binary property lists and executables.
    require(not PLAID.search(data), "Plaid credential or build setting")
    if b"\0" in data:
        require(not PLAID.search(data.replace(b"\0", b"")), "Plaid credential or build setting")


def check_plaid_client(data, *, loopback=False):
    # No other target or resource gets the helper's direct API capability.
    # OAuth uses the exact local return path /auth/callback. Keep every other
    # auth endpoint forbidden, including in the files that own that callback.
    if loopback:
        data = LOOPBACK_CALLBACK.sub(b"", data)
    content = data.replace(b"\0", b"").lower()
    if loopback:
        content = LOOPBACK_CALLBACK.sub(b"", content)
    markers = (b"production.plaid.com", b"sandbox.plaid.com", b"plaid-client-id", b"plaid-secret",
               b"relay_client_secret", b"stashed_plaid_key", *BANK_ENDPOINTS)
    require(not any(marker in content for marker in markers) and not UNSUPPORTED_API.search(content),
            "direct Plaid client")


def check_bank_helper(data, *, swift=False, engine=False):
    # Swift can inline short strings in machine instructions. Check the complete
    # endpoint set and Link request in source, plus forbidden markers in the build.
    content = data.replace(b"\0", b"")
    # Match complete literals before flattening NULs. Mach-O aligns adjacent C strings
    # with zero padding, so flattening first can join two unrelated endpoint names.
    checked = re.sub(rb'/(?:investments/(?:holdings|transactions)|liabilities)/get(?=["\x00]|$)', b"", data)
    checked = checked.replace(b"\0", b"")
    require(not UNSUPPORTED_API.search(checked.lower()), "unsupported bank endpoint")
    if engine:
        for allowed in (b'parameters["additional_consented_products"] = ["investments", "liabilities"].filter { status.missing.contains($0) }',
                        b'parameters["products"] = nil', b'parameters["optional_products"] = ["investments", "liabilities"]'):
            require(content.count(allowed) <= 1, "unexpected bank consent request")
            content = content.replace(allowed, b"")
    require(not re.search(rb'(?i)["\x27](?:[a-z_]+_)?products["\x27]', ONLY_TRANSACTIONS.sub(b"", content)),
            "unsupported bank product")
    require(not re.search(rb'(?i)(?:^|[^a-z0-9])(?:[0-9a-f]{24}|[0-9a-f]{30}|[0-9a-f]{32})(?:$|[^a-z0-9])',
                          content), "embedded bank credential")
    if swift:
        paths = re.findall(rb'"(/(?:link|item|accounts|institutions|transactions|investments|liabilities)/[^"]*)"', content)
        require(set(paths) <= BANK_ENDPOINTS, "unsupported bank endpoint")


def check_bank_contract():
    api = (ROOT / "BankHelper/BankAPI.swift").read_bytes()
    engine = (ROOT / "BankHelper/BankEngine.swift").read_bytes()
    endpoints = set(re.findall(rb'\bcase\s+\w+\s*=\s*"(/[^"]+)"', api))
    require(endpoints == BANK_ENDPOINTS, "bank helper endpoint set")
    require(set(re.findall(rb'"(https?://[^"]+)"', api)) ==
            {b"https://sandbox.plaid.com", b"https://production.plaid.com"}, "bank helper origins")
    require(engine.count(b'parameters["optional_products"] = ["investments", "liabilities"]') == 1 and
            b'details: request.interaction == "trialDetails"' in engine, "optional bank consent")
    require(engine.count(b'parameters["additional_consented_products"] = ["investments", "liabilities"].filter { status.missing.contains($0) }') == 1 and
            engine.count(b'parameters["products"] = nil') == 1 and b'case .upgrade, .confirmUpgrade:' in engine,
            "existing bank consent")
    require(len(ONLY_TRANSACTIONS.findall(engine)) == 1, "bank helper product set")


def check_authentication(name, data):
    if not re.match(r"^(?:App|BankHelper|ModelHelper|Extensions|Packages/[^/]+/Sources)/.*\.swift$", name):
        return
    # Prevent accidental direct Keychain calls outside the two process boundaries.
    if re.search(rb"\bSecItem(?:CopyMatching|Add|Update|Delete)\s*\(", data):
        require(name in {"BankHelper/BankVault.swift",
                         "Packages/FinanceServices/Sources/FinanceServices/SilentKeychain.swift"},
                "unscoped Keychain operation")
        require(b"interactionNotAllowed = true" in data and b"SecKeychainSetUserInteractionAllowed(false)" in data,
                "interactive Keychain operation")
    calls = re.findall(rb"\.evaluatePolicy\s*\(\s*\.(\w+)", data)
    require(not calls or (name == "App/AppState.swift" and calls == [b"deviceOwnerAuthenticationWithBiometrics"]),
            "authentication outside biometric unlock")


def source_content(name, data):
    check_authentication(name, data)
    check_model_keys(data)
    check_plaid(data)
    if re.fullmatch(r"BankHelper/[^/]+\.swift", name):
        check_bank_helper(data, swift=True, engine=name == "BankHelper/BankEngine.swift")
    elif name not in DIRECT_TOOLS:
        check_plaid_client(data, loopback=name in CALLBACK_FILES)
    # Detect a renamed export or a credential container even if its extension was changed.
    if name not in FIXTURES:
        head = data[:4096].lstrip(b"\xef\xbb\xbf \t\r\n")
        require(not head.startswith((b"SQLite format 3\0", b"%PDF-", b"PK\x03\x04")), "disguised document")
        require(not re.search(rb"(?im)^(?:OFXHEADER:|<OFX[>\s]|date,merchant,amount,category\b)", head), "statement export")
        require(not (head.startswith(b"{") and all(field in data for field in
                     (b'"ledgerID"', b'"recovery"', b'"recoveryConfirmed"'))), "ledger key file")


def source():
    paths = subprocess.check_output(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], cwd=ROOT)
    for raw in paths.split(b"\0"):
        if not raw:
            continue
        name = os.fsdecode(raw)
        require(name != "Config/LocalSigning.json", "local signing metadata")
        path = ROOT / name
        require(not path.is_symlink(), "source link")
        if not path.exists():
            continue
        if name in PULSE_ART:
            require(hashlib.sha256(path.read_bytes()).hexdigest() == PULSE_ART[name], "unreviewed dashboard artwork")
        else:
            require(name in FIXTURES or ART.fullmatch(name) or not PRIVATE.search(name), "private file type")
        require(path.is_file(), "unexpected source entry")
        data = path.read_bytes()
        source_content(name, data)
        if path.name in ("ProviderTests.swift", "LedgerStoreTests.swift", "WorkspaceLockChecks.swift"):
            data = re.sub(rb"https?://[^/\s:@]+:[^/\s@]+@(?:simplefin\.example|example\.org|bank\.example|bridge\.example)(?=[/:\x22])", b"", data)
        require(not SECRET.search(data), "sensitive source content")
    check_bank_contract()


def inspect_app(app, *, stapled=False):
    require(app.is_dir() and not app.is_symlink(), "missing application")
    expected = set(MANIFEST.read_text().splitlines())
    # Apple's ticket is distinct from Contents/_CodeSignature/CodeResources.
    # The submission to Apple must still pass without this extra file.
    if stapled:
        expected.add("Contents/CodeResources")
    allowed = expected | SIGNATURES | set(LINKS)
    directories = {str(parent) for name in allowed for parent in Path(name).parents}
    found = set()
    marks = ["sample.checking", "sample.credit", "sample.savings", "sample.investment", "Harbor Bank",
             "Juniper Investments", "Everyday Checking", "SampleLedger", "Market Rewards", "stashedAsk",
             "STASHED_VERIFICATION", "-verifyPersonalLedger", "PersonalLedgerVerification", "STASHED_EPHEMERAL_UI_TEST"]
    needles = [m.encode(codec) for m in marks for codec in ("utf8", "utf-16-le")]
    for path in app.rglob("*"):
        name = str(path.relative_to(app))
        if path.is_symlink():
            require(name in LINKS and os.readlink(path) == LINKS[name] and path.exists(), "unexpected link")
        elif path.is_dir():
            require(name in directories, "unexpected directory")
            continue
        else:
            require(name in allowed and name not in LINKS and path.is_file(), "unexpected bundle file")
            data = path.read_bytes()
            if name == "Contents/Resources/LICENSE.txt":
                require(data == (ROOT / "LICENSE").read_bytes(), "license mismatch")
            for prefix, folder in RESOURCES.items():
                if name.startswith(prefix):
                    require(data == (folder / path.name).read_bytes(), "resource mismatch")
            require(not data.startswith((b"SQLite format 3\0", b"%PDF-", b"PK\x03\x04")), "disguised document")
            require(not any(mark in data for mark in needles), "sample or diagnostic content")
            require(not re.search(rb"(?<!fossil-scm.org)/(?:Users|home)/[^/\x00\s]+/", data), "build path")
            require(not SECRET.search(data), "credential pattern")
            check_model_keys(data)
            check_plaid(data)
            if name == BANK_EXECUTABLE:
                check_bank_helper(data)
            else:
                check_plaid_client(data, loopback=name == "Contents/MacOS/Stashed")
        found.add(name)
    require(expected | set(LINKS) <= found, "incomplete application")
    if stapled:
        result = subprocess.run(["/usr/bin/xcrun", "stapler", "validate", str(app.resolve())],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
        require(result.returncode == 0, "invalid notarization ticket")


def preflight(archive):
    """Allow only known paths and framework links before invoking Archive Utility."""
    allowed = set(MANIFEST.read_text().splitlines()) | SIGNATURES | {"Contents/CodeResources"} | set(LINKS)
    dirs = {str(parent) for name in allowed for parent in Path(name).parents}
    seen = set()
    with zipfile.ZipFile(archive) as bundle:
        require(not bundle.comment and sum(f.file_size for f in bundle.infolist()) < 512 * 1024**2, "archive size")
        for info in bundle.infolist():
            prefix = "Stashed.app/"
            require(info.filename.startswith(prefix) and info.filename == info.orig_filename, "archive root")
            name = info.filename[len(prefix):]
            mode = stat.S_IFMT(info.external_attr >> 16)
            require(name not in seen and not info.comment and not (info.flag_bits & 1), "archive entry")
            seen.add(name)
            if info.is_dir():
                require((not name or name[:-1] in dirs) and not info.file_size and mode in (0, stat.S_IFDIR), "archive directory")
            elif name in LINKS:
                require(mode == stat.S_IFLNK and info.file_size < 256 and bundle.read(info) == os.fsencode(LINKS[name]), "archive link")
            else:
                require(name in allowed and mode in (0, stat.S_IFREG), "archive file")
        require(set(MANIFEST.read_text().splitlines()) | set(LINKS) | {"Contents/CodeResources"} <= seen, "incomplete archive")


def inspect_zip(archive, app):
    # ditto must preserve the checked app exactly. Reject macOS sidecars and extra root files.
    with zipfile.ZipFile(archive) as bundle:
        names = {f"Stashed.app/{p.relative_to(app)}": p for p in app.rglob("*")}
        names["Stashed.app"] = app
        seen = set()
        require(not bundle.comment, "archive comment")
        for info in bundle.infolist():
            key = info.filename.rstrip("/")
            require(key in names and key not in seen and not info.comment, "archive entry")
            seen.add(key)
            path = names[key]
            if info.is_dir():
                require(path.is_dir() and not path.is_symlink() and not info.file_size, "archive directory")
            else:
                expected = os.fsencode(os.readlink(path)) if path.is_symlink() else path.read_bytes()
                mode = stat.S_IFMT(info.external_attr >> 16)
                require(mode == stat.S_IFLNK if path.is_symlink() else mode in (0, stat.S_IFREG), "archive type")
                require(info.file_size == len(expected) and bundle.read(info) == expected, "archive contents")
        require(all(name in seen for name, p in names.items() if p.is_symlink() or p.is_file()), "archive omission")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--preflight", type=Path)
    parser.add_argument("--app", type=Path)
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--stapled", action="store_true", help="Require and validate Apple's notarization ticket")
    args = parser.parse_args()
    if (args.archive or args.stapled) and not args.app:
        parser.error("--archive and --stapled require --app")
    try:
        if args.preflight:
            preflight(args.preflight)
        elif args.app:
            inspect_app(args.app, stapled=args.stapled)
        else:
            source()
        if args.archive:
            inspect_zip(args.archive, args.app)
    except Rejected as problem:
        sys.exit("Privacy check failed (" + str(problem) + "). Details withheld.")
    except (OSError, subprocess.SubprocessError, zipfile.BadZipFile):
        sys.exit("Privacy check could not complete.")
    print("Privacy check passed.")
