"""Use only synthetic data, ephemeral state and in-process mock transports."""
import concurrent.futures
import io
from pathlib import Path
import secrets
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

from cryptography.exceptions import InvalidTag
import server
import manage


class Stub:
    def __init__(self):
        self.calls = []
        self.institution = "one"
        self.mask = "1234"
        self.ready = True
        self.precheck = True
        self.access = {}
        self.failure = {}
        self.url = "https://secure.plaid.com/hl/fictional"
        self.tag = secrets.token_hex()
        self.extra = {"access_token": self.tag, "private": self.tag}

    def count(self, path):
        return sum(op == path for op, _ in self.calls)

    def __call__(self, path, **data):
        self.calls.append((path, data))
        if path in self.failure:
            raise self.failure[path]
        account = dict(account_id="account", name="Everyday", mask=self.mask, type="credit",
                       subtype="credit card", balances={"current": 4.15, "iso_currency_code": "USD", **self.extra},
                       **self.extra)
        if path == "/link/token/create":
            return dict(link_token="link" + self.tag, hosted_link_url=self.url, **self.extra)
        if path == "/link/token/get":
            result = {"public_token": "public" + self.tag}
            if self.precheck:
                result.update(institution={"institution_id": self.institution}, accounts=[account])
            return {"link_sessions": [{"results": {"item_add_results": [result]}}] if self.ready else []}
        if path == "/item/public_token/exchange":
            time.sleep(0.005)
            access = secrets.token_hex()
            identity = secrets.token_hex()
            self.access[access] = identity
            return {"access_token": access, "item_id": identity}
        if path == "/accounts/get":
            return {"item": dict(item_id=self.access[data["access_token"]], institution_id=self.institution,
                                 **self.extra), "accounts": [account], **self.extra}
        if path == "/institutions/get_by_id":
            return {"institution": dict(institution_id=self.institution, name="Example", **self.extra)}
        if path == "/transactions/sync":
            row = dict(transaction_id="posted", account_id="account", date="2025-01-01", name="Fictional",
                       pending=False, amount=1.22, iso_currency_code="USD", pending_transaction_id="pending",
                       personal_finance_category=dict(primary="TRANSFER_IN", **self.extra), **self.extra)
            return dict(added=[row], modified=[dict(row, transaction_id="changed", amount=-1.20)],
                        removed=[{"transaction_id": "pending", **self.extra}], has_more=False,
                        next_cursor="cursor", transactions_update_status="HISTORICAL_UPDATE_COMPLETE", **self.extra)
        if path == "/item/remove":
            self.access.pop(data["access_token"])
            return self.extra
        raise AssertionError("Unexpected operation")


class RelayTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parent)
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.key = secrets.token_bytes(32)
        self.bearer = secrets.token_urlsafe(32)
        self.upstream = Stub()
        self.relay = self.reopen()

    def reopen(self):
        vault = server.Vault(self.directory, self.key, "sandbox", "test")
        return server.Relay("sandbox", self.bearer, vault, self.upstream)

    def request(self, action="start", handle=None, *, status=200, relay=None, override=None, raw=None, **args):
        body = {"environment": "sandbox"}
        if handle:
            body.update(link_id=handle)
        data = raw or server.encode(dict(body, **args))
        env = {"PATH_INFO": "/v1/plaid/" + action, "REQUEST_METHOD": "POST",
               "HTTP_AUTHORIZATION": "Bearer " + self.bearer, "CONTENT_TYPE": "application/json",
               "CONTENT_LENGTH": str(len(data)), "wsgi.input": io.BytesIO(data)}
        env.update(override or {})
        response = Mock()
        output = b"".join((relay or self.relay)(env, response))
        code, headers = response.call_args.args
        self.assertEqual(int(code.split()[0]), status)
        self.assertEqual(dict(headers)["Cache-Control"], "no-store")
        self.assertNotIn(self.upstream.tag.encode(), output)
        self.assertNotIn(self.bearer.encode(), output)
        return server.decode(output)

    def test_pending_complete_and_restart_concurrently(self):
        self.upstream.ready = False
        start = self.request()
        self.assertEqual(set(start), {"link_id", "url"})
        handle = start["link_id"]
        self.assertRegex(handle, r"^[\w-]{43}$")
        config = self.upstream.calls[0][1]
        self.assertEqual(config["products"], ["transactions"])
        self.assertEqual(self.request("finish", handle), {"ready": False})
        self.request("sync", handle, status=409)
        self.upstream.ready = True
        relays = [self.reopen() for _ in range(4)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as executor:
            responses = list(executor.map(lambda r: self.request("finish", handle, relay=r), relays))
        self.assertEqual(responses, [{"ready": True}] * 4)
        self.assertEqual(self.upstream.count("/item/public_token/exchange"), 1)
        self.assertTrue(self.request("finish", handle, relay=self.reopen())["ready"])
        for path in self.directory.iterdir():
            data = path.read_bytes()
            for sensitive in [handle, self.upstream.tag, self.bearer, *self.upstream.access]:
                self.assertNotIn(sensitive.encode(), data)
        for key, env in [(secrets.token_bytes(32), "sandbox"), (self.key, "production")]:
            with self.assertRaises(InvalidTag):
                server.Vault(self.directory, key, env, "test")

    def test_whitelisted_accounts_and_sync(self):
        handle = self.request()["link_id"]
        self.request("finish", handle)
        accounts = self.request("accounts", handle)
        self.assertEqual(accounts["item"]["institution_name"], "Example")
        self.assertEqual(accounts["item"]["item_id"], handle)
        self.assertNotIn(accounts["item"]["item_id"], self.upstream.access.values())
        self.assertEqual(accounts["accounts"][0]["balances"]["current"], 4.15)
        page = self.request("sync", handle, cursor=None)
        self.assertNotIn("cursor", self.upstream.calls[-1][1])
        self.assertEqual(page["removed"], [{"transaction_id": "pending", "account_id": None}])
        self.assertEqual(page["modified"][0]["amount"], -1.2)
        self.request("sync", handle, cursor=page["next_cursor"])
        self.assertEqual(self.upstream.calls[-1][1]["count"], 500)
        self.assertEqual(self.upstream.calls[-1][1]["cursor"], "cursor")
        code = "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"
        self.upstream.failure["/transactions/sync"] = server.Problem(code)
        self.assertEqual(self.request("sync", handle, status=502), {"error": code})

    def test_duplicate_rejected_before_exchange_distinct_bank_or_card_allowed(self):
        first = self.request()["link_id"]
        self.request("finish", first)
        second = self.request()["link_id"]
        self.assertEqual(self.request("finish", second, status=409), {"error": "DUPLICATE_ITEM"})
        self.assertEqual(self.upstream.count("/item/public_token/exchange"), 1)
        self.upstream.mask = "5678"
        self.request("finish", self.request()["link_id"])
        self.upstream.institution = "two"
        self.request("finish", self.request()["link_id"])
        self.assertEqual(len(self.upstream.access), 3)
        self.assertEqual(self.upstream.count("/item/remove"), 0)

    def test_duplicate_after_exchange_revokes_only_new_item_and_retries(self):
        self.request("finish", self.request()["link_id"])
        original = dict(self.upstream.access)
        self.upstream.precheck = False
        second = self.request()["link_id"]
        self.upstream.failure["/item/remove"] = server.Problem()
        self.request("finish", second, status=502)
        del self.upstream.failure["/item/remove"]
        self.assertEqual(self.request("finish", second, status=409, relay=self.reopen()), {"error": "DUPLICATE_ITEM"})
        self.assertEqual(self.upstream.access, original)
        self.assertEqual(self.upstream.count("/item/public_token/exchange"), 2)

    def test_failed_lookup_then_retry_and_safe_removal(self):
        pending = self.request()["link_id"]
        self.request("remove", pending)
        self.request("finish", pending, status=404)
        self.assertEqual(self.upstream.count("/item/remove"), 0)
        handle = self.request()["link_id"]
        self.upstream.failure["/accounts/get"] = server.Problem()
        self.request("finish", handle, status=502)
        self.upstream.failure.clear()
        self.request("finish", handle, relay=self.reopen())
        self.assertEqual(self.upstream.count("/item/public_token/exchange"), 1)
        self.upstream.failure["/item/remove"] = server.Problem()
        self.request("remove", handle, status=502)
        self.assertEqual(len(self.upstream.access), 1)
        self.upstream.failure.clear()
        self.assertEqual(self.request("remove", handle, relay=self.reopen()), {})
        self.assertEqual(self.request("remove", handle), {})
        self.assertEqual(len(self.upstream.access), 0)
        self.request("accounts", handle, status=404)

    def test_offline_rotation_and_revoke_all(self):
        handle = self.request()["link_id"]
        self.request("finish", handle)
        self.request()
        replacement = secrets.token_urlsafe(32)
        manage.rotate(self.relay.vault, replacement)
        with self.assertRaises(InvalidTag):
            self.reopen()
        self.key = server.decode_key(replacement)
        reopened = self.reopen()
        self.request("accounts", handle, relay=reopened)
        self.upstream.failure["/item/remove"] = server.Problem()
        with self.assertRaises(server.Problem):
            manage.revoke_all(reopened)
        self.upstream.failure.clear()
        manage.revoke_all(self.reopen())
        self.request("accounts", handle, status=404, relay=self.reopen())
        self.assertEqual(self.upstream.access, {})

    def test_refuse_in_tree_state_and_short_or_shared_credentials(self):
        env = {"PLAID_ENVIRONMENT": "sandbox", "RELAY_CLIENT_ID": "client",
               "RELAY_CLIENT_SECRET": secrets.token_hex(16), "STASHED_PLAID_STATE": str(self.directory),
               "STASHED_PLAID_KEY": secrets.token_urlsafe(32), "STASHED_PLAID_BEARER": self.bearer}
        for config in [env, dict(env, STASHED_PLAID_KEY=self.bearer), dict(env, PLAID_ENVIRONMENT="unknown")]:
            with self.assertRaises(ValueError):
                server.from_environment(config)
        with self.assertRaises(ValueError):
            server.Relay("sandbox", "short", self.relay.vault, self.upstream)

    def test_two_page_simulator_and_resume(self):
        self.relay.plaid = SimulatedBank()
        handle = self.request()["link_id"]
        self.request("finish", handle)
        first = self.request("sync", handle)
        self.assertTrue(first["has_more"])
        second = self.request("sync", handle, cursor=first["next_cursor"])
        self.assertFalse(second["has_more"])
        self.assertTrue(second["modified"])
        self.assertTrue(second["removed"])
        resumed = self.request("sync", handle, cursor=second["next_cursor"])
        self.assertFalse(resumed["added"] + resumed["modified"] + resumed["removed"])

    def test_invalid_inputs_never_contact_plaid(self):
        self.request(status=401, override={"HTTP_AUTHORIZATION": "Bearer wrong"})
        self.request(status=400, override={"REQUEST_METHOD": "GET"})
        self.request(status=400, override={"QUERY_STRING": "test=1"})
        self.request(status=400, override={"HTTP_ORIGIN": "https://example.org"})
        self.request(status=400, raw=b'{"environment":"production","environment":"sandbox"}')
        self.request(status=400, raw=b"x" * (server.MAX_BODY + 1))
        self.request("sync", "bad", status=400)
        self.request("sync", secrets.token_urlsafe(32), cursor=1, status=400)
        self.request(status=409, environment="production")
        self.request(status=400, products=["auth"])
        self.assertFalse(self.upstream.calls)

    def test_invalid_origin_and_uncertain_exchange(self):
        self.upstream.url = "https://secure.plaid.com.example.org/hl/wrong"
        self.request(status=502)
        self.upstream.url = "https://secure.plaid.com/hl/fictional"
        handle = self.request()["link_id"]
        self.upstream.failure["/item/public_token/exchange"] = RuntimeError(self.upstream.tag)
        self.request("finish", handle, status=500)
        self.assertEqual(self.request("finish", handle, status=409, relay=self.reopen()),
                         {"error": "EXCHANGE_UNCERTAIN"})
        self.assertEqual(self.upstream.count("/item/public_token/exchange"), 1)

    @patch("server.http.client.HTTPSConnection")
    def test_no_redirect_and_no_upstream_error_echo(self, connection):
        reply = connection.return_value.getresponse.return_value
        reply.status = 302
        reply.read.return_value = server.encode({"error_code": self.upstream.tag, "error_message": self.bearer})
        self.relay.plaid = server.Plaid("sandbox", "client", self.upstream.tag)
        self.assertEqual(self.request(status=502), {"error": "UPSTREAM_ERROR"})
        connection.assert_called_once()
        self.assertEqual(connection.call_args.args, ("sandbox.plaid.com",))
        connection.return_value.close.assert_called_once()


class SimulatedBank(Stub):
    """Only used by the optional Swift client integration test."""
    def __call__(self, path, **data):
        reply = super().__call__(path, **data)
        if path == "/transactions/sync":
            if "cursor" not in data:
                reply.update(has_more=True, next_cursor="page2", modified=[], removed=[])
            elif data["cursor"] == "page2":
                reply.update(added=[])
            elif data["cursor"] == "cursor":
                reply.update(added=[], modified=[], removed=[])
            else:
                raise AssertionError("Unknown test cursor")
        return reply


def loopback():
    import logging
    import os
    import signal
    from waitress import serve

    def stop(*_):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, stop)
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    with tempfile.TemporaryDirectory(prefix="simulator-", dir=Path(__file__).resolve().parent) as tmp:
        vault = server.Vault(tmp, secrets.token_bytes(32), "sandbox", "test")
        app = server.Relay("sandbox", os.environ["STASHED_TEST_BEARER"], vault, SimulatedBank())
        serve(app, host="127.0.0.1", port=int(os.environ.get("PORT", "8765")),
              max_request_body_size=server.MAX_BODY, expose_tracebacks=False)


if __name__ == "__main__":
    import sys
    if sys.argv[1:] == ["--loopback"]:
        loopback()
    else:
        unittest.main()
