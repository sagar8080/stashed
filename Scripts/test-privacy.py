#!/usr/bin/env python3
"""Only generated placeholders, no access to user data or the real application."""
from pathlib import Path
import base64
import json
import plistlib
import re
import runpy
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

gate = runpy.run_path(str(Path(__file__).with_name("privacy-check.py")))
inspect = gate["inspect_app"]
signing = runpy.run_path(str(Path(__file__).with_name("sign-local.py")))


class LocalSigningTests(unittest.TestCase):
    def test_select_application_identity_only(self):
        key = "A" * 40
        rows = [f'  1) {key} "Developer ID Application: Example (TESTTEAM01)"',
                f'  2) {"B" * 40} "Apple Development: Example (TESTTEAM01)"',
                f'  3) {"C" * 40} "Developer ID Installer: Example (TESTTEAM01)"']
        found = signing["available"]("\n".join(rows))
        self.assertEqual(found, {key: "TESTTEAM01"})
        self.assertEqual(signing["select"](found), {"fingerprint": key, "team": "TESTTEAM01"})
        for identities in [{}, {**found, "D" * 40: "TESTTEAM02"}]:
            with self.assertRaises(ValueError):
                signing["select"](identities)
        with self.assertRaises(ValueError):
            signing["select"](found, "D" * 40)

    def test_private_signing_pin(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "pin"
            pin = {"team": "TESTTEAM01", "fingerprint": "B" * 40}
            path.write_text(json.dumps(pin))
            path.chmod(0o600)
            self.assertEqual(signing["read_pin"](path), pin)
            link = path.with_name("link")
            link.symlink_to(path)
            with self.assertRaises(ValueError):
                signing["read_pin"](link)
            path.chmod(0o644)
            with self.assertRaises(ValueError):
                signing["read_pin"](path)
            path.chmod(0o600)
            path.write_text(json.dumps(dict(pin, fingerprint="-")))
            with self.assertRaises(ValueError):
                signing["read_pin"](path)


class PrivacyTests(unittest.TestCase):
    def test_dashboard_artwork_cannot_be_replaced_by_filename(self):
        source = gate["source"]
        with tempfile.TemporaryDirectory() as folder, patch.dict(source.__globals__, ROOT=Path(folder)):
            for name in gate["PULSE_ART"]:
                path = Path(folder) / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"unreviewed replacement")
                with self.subTest(name=name), patch.object(subprocess, "check_output", return_value=name.encode() + b"\0"):
                    with self.assertRaisesRegex(gate["Rejected"], "unreviewed dashboard artwork"):
                        source()

    def test_only_workspace_unlock_can_prompt(self):
        check = gate["check_authentication"]
        check("App/AppState.swift", b"ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,")
        for name, source in [
            ("App/AppState.swift", b"ctx.evaluatePolicy(.deviceOwnerAuthentication,"),
            ("App/Ask.swift", b"ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,"),
            ("App/ChatGPTVault.swift", b"SecItemCopyMatching(query, nil)"),
            ("BankHelper/BankVault.swift", b"SecItemDelete(query)"),
            ("Packages/FinanceServices/Sources/Example.swift", b"SecItemUpdate(item, change)"),
        ]:
            with self.assertRaises(gate["Rejected"]):
                check(name, source)

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.app = Path(folder.name)
        for name in gate["MANIFEST"].read_text().splitlines():
            file = self.app / name
            file.parent.mkdir(parents=True, exist_ok=True)
            content = (gate["ROOT"] / "LICENSE").read_bytes() if name == "Contents/Resources/LICENSE.txt" else b"placeholder"
            for prefix, folder in gate["RESOURCES"].items():
                if name.startswith(prefix):
                    content = (folder / file.name).read_bytes()
            file.write_bytes(content)
        for name, dest in gate["LINKS"].items():
            (self.app / name).symlink_to(dest)

    def test_release_license_matches_source(self):
        (self.app / "Contents/Resources/LICENSE.txt").write_bytes(b"changed")
        with self.assertRaisesRegex(gate["Rejected"], "license mismatch"):
            inspect(self.app)

    def test_expected_layout(self):
        inspect(self.app)

    def test_only_validated_stapled_release_allows_ticket(self):
        ticket = self.app / "Contents/CodeResources"
        with patch.object(subprocess, "run") as validate:
            with self.assertRaises(gate["Rejected"]):
                inspect(self.app, stapled=True)
            ticket.write_bytes(b"fixture ticket")
            with self.assertRaises(gate["Rejected"]):
                inspect(self.app)
            validate.assert_not_called()
            validate.return_value.returncode = 1
            with self.assertRaisesRegex(gate["Rejected"], "invalid notarization ticket"):
                inspect(self.app, stapled=True)
            validate.return_value.returncode = 0
            inspect(self.app, stapled=True)
            self.assertEqual(validate.call_args.args[0], ["/usr/bin/xcrun", "stapler", "validate", str(self.app.resolve())])
            ticket.write_bytes(b"sample.checking")
            with self.assertRaises(gate["Rejected"]):
                inspect(self.app, stapled=True)

    def test_unlisted_files(self):
        for name in ("ledger.sqlite", "photo.png", "unreviewed", "report.csv", "token.p8"):
            p = self.app / "Contents/Resources" / name
            p.touch()
            with self.assertRaises(gate["Rejected"]):
                inspect(self.app)
            p.unlink()

    def test_embedded_content(self):
        for marker in (b"STASHED_VERIFICATION", b"-verifyPersonalLedger", b"sample.checking", "SampleLedger".encode("utf-16-le"),
                       b"/Users/example/build/", b"-----BEGIN " + b"PRIVATE KEY-----"):
            (self.app / "Contents/MacOS/Stashed").write_bytes(marker)
            with self.assertRaises(gate["Rejected"]):
                inspect(self.app)

    def test_model_credentials_rejected_in_source_and_release(self):
        prefix = b"sk-"
        dummy = b"x" * 35
        values = [prefix + service + dummy for service in (b"", b"proj-", b"ant-api03-", b"admin-", b"svcacct-")]
        settings = [b"OPENAI" + b"_API_KEY", b"ANTHROPIC" + b"_API_KEY",
                    b"let openAIKey: String = " + b'"' + dummy + b'"',
                    b"<key>AnthropicAPIKey</key><string>" + dummy + b"</string>"]
        for value in values + settings:
            for codec in ("utf8", "utf-16-le", "utf-16-be"):
                data = value.decode().encode(codec)
                for path in ("Config/Release.xcconfig", "App/Keys.swift", "Packages/FinanceCloud/Sources/Cloud.swift"):
                    with self.assertRaises(gate["Rejected"]):
                        gate["source_content"](path, data)
                for executable in ("Contents/MacOS/Stashed", gate["BANK_EXECUTABLE"]):
                    file = self.app / executable
                    file.write_bytes(data)
                    with self.assertRaises(gate["Rejected"]):
                        inspect(self.app)
                    file.write_bytes(b"placeholder")

    def test_key_validation_and_runtime_headers_are_allowed(self):
        gate["source_content"]("Cloud.swift", b'key.hasPrefix("sk-proj-")')
        gate["source_content"]("Cloud.swift", b'request.setValue(apiKey, forHTTPHeaderField: "x-api-key")')
        gate["source_content"]("Cloud.swift", b'request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")')
        gate["source_content"]("Cloud.swift", b'sk-proj-\0' + b"x" * 40)

    def test_oauth_credentials_are_rejected_without_echoing_values(self):
        # Synthetic values only. Construct credential shapes at runtime so this
        # test's source must pass exactly the same gate as production code.
        dummy = b"Ab_9" * 9
        jwt = b".".join(base64.urlsafe_b64encode(part).rstrip(b"=") for part in
                        (b'{"alg":"RS256"}', b'{"sub":"fixture"}', b"fake signature"))
        examples = [
            jwt, b"rt_" + dummy, b"rt-" + dummy,
            b"CHATGPT_REFRESH_TOKEN=" + dummy,
            b"OPENAI_ACCESS_TOKEN = " + dummy,
            b"let idToken: String? = " + b'"' + dummy + b'"',
            b'{"access_token":"' + dummy + b'"}',
            b'{"refreshToken":"' + dummy + b'"}',
            b'{"id_token":"' + dummy + b'"}',
            b'{"chatGPTOAuthToken":"' + dummy + b'"}',
            b'Authorization: Bearer ' + dummy + b"==",
            b"refresh_token=" + dummy + b"&grant_type=refresh_token",
            b'<key>OpenAIRefreshToken</key><string>' + dummy + b'</string>',
            b'\\"access_token\\":\\"' + dummy + b'\\"',
        ]
        data = [example.decode().encode(codec) for example in examples for codec in ("utf8", "utf-16-le", "utf-16-be")]
        data.append(plistlib.dumps({"logins": [{"refresh_token": dummy.decode()}]}, fmt=plistlib.FMT_BINARY))
        for value in data:
            for path in ("App/Secrets.swift", "Config/Debug.xcconfig", "Fixtures/response.json", "Resources/trace.txt"):
                with self.assertRaises(gate["Rejected"]) as rejected:
                    gate["source_content"](path, value)
                self.assertEqual(str(rejected.exception), "OAuth credential")
            for name in ("Contents/MacOS/Stashed", gate["BANK_EXECUTABLE"], "Contents/Info.plist"):
                file = self.app / name
                file.write_bytes(value)
                with self.assertRaises(gate["Rejected"]):
                    inspect(self.app)
                file.write_bytes(b"placeholder")

    def test_oauth_placeholders_headers_and_code_are_not_credentials(self):
        examples = [
            b'let refreshToken: String?', b'request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")',
            b'{"access_token":"first-synthetic-access","refresh_token":"synthetic+refresh/="}',
            b'{"id_token":"<insert-a-token-only-at-runtime>"}',
            b'OPENAI_ACCESS_TOKEN=$(OPENAI_ACCESS_TOKEN)',
            b'client_id=dynamic_agent_client&scope=openid+profile+email+offline_access',
            b'let accessToken = ChatGPTVault.accessToken(reference: id)',
            b'refresh_token=\0' + b"x" * 42,
            b'Bearer \0' + b"x" * 42, b'rt_\0' + b"x" * 42,
            b'{"grant_type":"refresh_token","refresh_token":refresh}',
        ]
        for value in examples:
            gate["source_content"]("Cloud.swift", value)
            executable = self.app / "Contents/MacOS/Stashed"
            executable.write_bytes(value)
            inspect(self.app)

    def test_oauth_callback_does_not_permit_other_bank_endpoints(self):
        route = b"/auth/" + b"callback"
        for path in gate["CALLBACK_FILES"]:
            gate["source_content"](path, b'"' + route + b'?"')
            for endpoint in (b"get", b"callback_extra", b"callback/get"):
                with self.assertRaises(gate["Rejected"]):
                    gate["source_content"](path, b"/auth/" + endpoint)
        for path in ("App/Bank.swift", "BankHelper/BankAPI.swift"):
            with self.assertRaises(gate["Rejected"]):
                gate["source_content"](path, route)
        file = self.app / "Contents/MacOS/Stashed"
        file.write_bytes(route + b"\0ordinary")
        inspect(self.app)
        file.write_bytes(route + b"?state=\0/auth/get")
        with self.assertRaises(gate["Rejected"]):
            inspect(self.app)

    def test_plaid_developer_credentials(self):
        # Generate synthetic matches without keeping a realistic credential in the tests.
        dummy = b"x" * 32
        setting = b"PLAID" + b"_SECRET"
        for data in (setting + b"=" + dummy,
                     b"RELAY_CLIENT_SECRET=" + dummy, b"STASHED_PLAID_KEY=" + dummy,
                     b"STASHED_PLAID_BEARER=" + dummy,
                     b"secrets.PLAID" + b"_CLIENT_ID",
                     b'{"client_id":"' + dummy + b'"}',
                     b'{"secret":"' + dummy + b'"}',
                     b'let plaidSecret = "' + dummy + b'"',
                     b'let clientID: String = "' + dummy + b'"',
                     b'let secret: String = "' + dummy + b'"',
                     b'<key>PlaidClientID</key><string>' + dummy + b'</string>',
                     b'PlaidConnection(clientID: "' + dummy + b'", secret: key)',
                     b'request.setValue("' + dummy + b'", forHTTPHeaderField: "PLAID-' + b'SECRET")',
                     b"access-production-" + dummy, b"public-sandbox-" + dummy, b"link-development-" + dummy):
            with self.assertRaises(gate["Rejected"]):
                gate["source_content"]("settings.swift", data)
            with self.assertRaises(gate["Rejected"]):
                gate["source_content"]("BankHelper/BankAPI.swift", data)
            for codec in ("utf8", "utf-16-le", "utf-16-be"):
                for executable in ("Contents/MacOS/Stashed", gate["BANK_EXECUTABLE"]):
                    file = self.app / executable
                    file.write_bytes(data.decode().encode(codec))
                    with self.assertRaises(gate["Rejected"]):
                        inspect(self.app)
                    file.write_bytes(b"placeholder")

    def test_no_direct_plaid_in_mac_target(self):
        for path in ("App/Transport.swift", "Packages/FinanceIntegrations/Sources/Bridge.swift",
                     "Packages/FinanceCore/Sources/Unsafe.swift", "Extensions/Transport.swift",
                     "Config/Bank.xcconfig", "BankHelper/Info.plist", "ModelHelper/Transport.swift", "Resources/Client.json"):
            for literal in (b"production.plaid.com", b"Sandbox.Plaid.com", b"PLAID-SECRET", b"/item/public_token/exchange",
                            b"/transactions/sync", b"/transfer/create"):
                with self.assertRaises(gate["Rejected"]):
                    gate["source_content"](path, literal)

    def test_bank_helper_is_the_only_packaged_direct_client(self):
        data = (b'request.setValue(keys.clientID, forHTTPHeaderField: "PLAID-CLIENT-ID")\n'
                b'request.setValue(keys.secret, forHTTPHeaderField: "PLAID-SECRET")')
        gate["source_content"]("Tools/Plaid/server.py", data)
        gate["source_content"]("BankHelper/BankAPI.swift", data)
        for codec in ("utf8", "utf-16-le", "utf-16-be"):
            (self.app / gate["BANK_EXECUTABLE"]).write_bytes(data.decode().encode(codec))
            inspect(self.app)
            for name in ("Contents/MacOS/Stashed", gate["BANK_CONTENTS"] + "Info.plist",
                         "Contents/XPCServices/StashedModelHelper.xpc/Contents/MacOS/StashedModelHelper"):
                file = self.app / name
                file.write_bytes(data.decode().encode(codec))
                with self.assertRaises(gate["Rejected"]):
                    inspect(self.app)
                file.write_bytes(b"placeholder")

    def test_bank_detail_literals_remain_separate_in_binary(self):
        gate["check_bank_helper"](b"/liabilities/get\0\0/investments/holdings/get\0/investments/transactions/get\0")
        with self.assertRaises(gate["Rejected"]):
            gate["check_bank_helper"](b"/liabilities/get\0\0/investments/holdings/get/extra\0")

    def test_bank_helper_rejects_other_products_and_embedded_keys(self):
        gate["source_content"]("BankHelper/BankEngine.swift", b'"products": ["transactions"]')
        for data in (b'"/transfer/create"', b'"/bank_transfer/create"', b'"/payment_initiation/payment/create"',
                     b'"/auth/get"', b'"/processor/token/create"', b'"/investments/holdings/get/more"', b'"/investments/refresh"', b'"/liabilities/update"',
                     b'"products": ["transactions", "auth"]', b'"optional_products": ["transfer"]',
                     b'"additional_consented_products": ["liabilities"]', b'"products": requested',
                     b'"' + b"ab" * 12 + b'"', b'"' + b"cd" * 15 + b'"'):
            with self.assertRaises(gate["Rejected"]):
                gate["source_content"]("BankHelper/BankAPI.swift", data)
            for codec in ("utf8", "utf-16-le", "utf-16-be"):
                (self.app / gate["BANK_EXECUTABLE"]).write_bytes(data.decode().encode(codec))
                with self.assertRaises(gate["Rejected"]):
                    inspect(self.app)

    def test_existing_link_consent_is_limited_to_the_engine_and_reviewed_pair(self):
        consent = b'parameters["additional_consented_products"] = ["investments", "liabilities"].filter { status.missing.contains($0) }'
        gate["source_content"]("BankHelper/BankEngine.swift", consent)
        for path, data in [
            ("BankHelper/BankAPI.swift", consent),
            ("BankHelper/BankEngine.swift", consent + b"\\n" + consent),
            ("BankHelper/BankEngine.swift", consent.replace(b"liabilities", b"auth")),
            ("BankHelper/BankEngine.swift", consent.replace(b"status.missing.contains($0)", b"true")),
            ("BankHelper/BankEngine.swift", consent.split(b".filter")[0]),
            ("BankHelper/BankEngine.swift", b'parameters["additional_consented_products"] = products'),
        ]:
            with self.assertRaises(gate["Rejected"]):
                gate["source_content"](path, data)

    def test_bank_ipc_peer_requirements_stay_in_sync(self):
        def policy(path):
            text = (gate["ROOT"] / path).read_text()
            return text[text.index("@objc(StashedBankProtocol)"):text.index("\n}\n", text.index("private enum BankWire"))]
        self.assertEqual(policy("App/BankHelperClient.swift"), policy("BankHelper/main.swift"))

    def test_bank_helper_sandbox_and_bundle_membership(self):
        directory = gate["ROOT"] / "BankHelper"
        permissions = plistlib.loads((directory / "BankHelper.entitlements").read_bytes())
        self.assertEqual(permissions, {"com.apple.security.app-sandbox": True, "com.apple.security.network.client": True})
        self.assertEqual(plistlib.loads((directory / "Info.plist").read_bytes())["XPCService"],
                         {"ServiceType": "Application", "JoinExistingSession": True})
        (self.app / gate["BANK_EXECUTABLE"]).unlink()
        with self.assertRaises(gate["Rejected"]):
            inspect(self.app)

    def test_only_the_app_and_widget_share_a_folder(self):
        root = Path(__file__).resolve().parents[1]
        # The source grants no group: the release script adds one, for the signing team, to these two alone.
        for path in list((root / "Config").glob("*.entitlements")) + [root / "BankHelper/BankHelper.entitlements"]:
            self.assertNotIn("com.apple.security.application-groups", plistlib.loads(path.read_bytes()), path.name)
        script = (root / "Scripts/build-release.sh").read_text()
        self.assertEqual(re.findall(r"^    with_group (\w+)$", script, re.M), ["StashedWidget", "Stashed"])
        self.assertEqual(script.count("$STASHED_TEAM_ID.com.stashed.personal.widget"), 1)
        verify = (root / "Scripts/verify-release.swift").read_text()
        self.assertEqual(verify.count("sharesFigures: true"), 2)
        self.assertIn('[team + ".com.stashed.personal.widget"]', verify)
        shelf = (root / "App/Widget/DeskFigures.swift").read_text()
        self.assertIn('suffix = ".com.stashed.personal.widget"', shelf)

    @unittest.skipUnless(sys.platform == "darwin", "Requires macOS plutil")
    def test_bank_helper_has_an_isolated_xpc_target(self):
        project = gate["ROOT"] / "Stashed.xcodeproj/project.pbxproj"
        parsed = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", project]))
        objects = parsed["objects"]
        targets = {objects[k]["name"]: k for k in objects[parsed["rootObject"]]["targets"]}
        bank = objects[targets["BankHelper"]]
        app = objects[targets["Stashed"]]
        self.assertEqual(bank["productType"], "com.apple.product-type.xpc-service")
        self.assertEqual(objects[bank["productReference"]]["path"], "StashedBankHelper.xpc")
        self.assertFalse(bank["packageProductDependencies"])
        self.assertFalse(bank["dependencies"])
        self.assertEqual([objects[k]["path"] for k in bank["fileSystemSynchronizedGroups"]], ["BankHelper"])
        self.assertTrue(all(not objects[k]["files"] for k in bank["buildPhases"]))
        self.assertTrue(any(objects[k]["target"] == targets["BankHelper"] for k in app["dependencies"]))
        embed = next(objects[k] for k in app["buildPhases"] if objects[k].get("name") == "Embed XPC Services")
        self.assertTrue(any(objects[k]["fileRef"] == bank["productReference"] and
                            "CodeSignOnCopy" in objects[k]["settings"]["ATTRIBUTES"] for k in embed["files"]))
        configs = [objects[k] for k in objects[bank["buildConfigurationList"]]["buildConfigurations"]]
        self.assertEqual({c["name"] for c in configs}, {"Debug", "Release"})
        for config in configs:
            settings = config["buildSettings"]
            self.assertEqual(settings["PRODUCT_BUNDLE_IDENTIFIER"], "com.stashed.personal.BankHelper")
            self.assertEqual(settings["PRODUCT_NAME"], "StashedBankHelper")
            self.assertEqual(settings["INFOPLIST_FILE"], "BankHelper/Info.plist")
            self.assertEqual(settings["CODE_SIGN_ENTITLEMENTS"], "BankHelper/BankHelper.entitlements")

    def test_private_source_names(self):
        for name in ("keyring.json", "data/keyring.json.old", "data.sqlite.bak", "statement.CSV.copy", "preview.ips"):
            self.assertIsNotNone(gate["PRIVATE"].search(name))

    def test_renamed_workspace_data(self):
        for data in (b"SQLite format 3\0", b"  %PDF-1.7", b"OFXHEADER:100", b" <OFX>",
                     b'{"ledgerID":"","recovery":{},"recoveryConfirmed":true}', b"Date,Merchant,Amount,Category\n"):
            with self.assertRaises(gate["Rejected"]):
                gate["source_content"]("notes.txt", data)

    def test_replaced_resource(self):
        (self.app / "Contents/Resources/Docling/README.md").write_bytes(b"changed")
        with self.assertRaises(gate["Rejected"]):
            inspect(self.app)

    def test_reject_unsafe_paths_before_unpacking(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "bad.zip"
            for name in ("Stashed.app/../unexpected", "Stashed.app/Contents/extra", "/private/file"):
                with zipfile.ZipFile(archive, "w") as z:
                    z.writestr(name, b"placeholder")
                with self.assertRaisesRegex(gate["Rejected"], "archive (file|root)"):
                    gate["preflight"](archive)
            with zipfile.ZipFile(archive, "w") as z:
                info = zipfile.ZipInfo("Stashed.app/" + next(iter(gate["LINKS"])))
                info.external_attr = (stat.S_IFLNK | 0o777) << 16
                z.writestr(info, b"../../..")
            with self.assertRaisesRegex(gate["Rejected"], "archive link"):
                gate["preflight"](archive)

    def test_archive_extra(self):
        (self.app / "Contents/CodeResources").write_bytes(b"placeholder")
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "copy.zip"
            with zipfile.ZipFile(archive, "w") as z:
                for p in self.app.rglob("*"):
                    if p.is_symlink() or p.is_file():
                        data = str(p.readlink()).encode() if p.is_symlink() else p.read_bytes()
                        info = zipfile.ZipInfo("Stashed.app/" + str(p.relative_to(self.app)))
                        info.external_attr = ((stat.S_IFLNK if p.is_symlink() else stat.S_IFREG) | 0o644) << 16
                        z.writestr(info, data)
            gate["inspect_zip"](archive, self.app)
            gate["preflight"](archive)
            with zipfile.ZipFile(archive, "a") as z:
                z.writestr("extra", b"placeholder")
            with self.assertRaises(gate["Rejected"]):
                gate["inspect_zip"](archive, self.app)

    def test_escaping_link(self):
        p = self.app / "Contents/Resources/Assets.car"
        p.unlink()
        p.symlink_to("../../..")
        with self.assertRaises(gate["Rejected"]):
            inspect(self.app)


if __name__ == "__main__":
    unittest.main()
