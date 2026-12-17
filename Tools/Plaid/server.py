"""Single-owner, single-environment Plaid relay for Stashed."""
import base64
import contextlib
import decimal
import fcntl
import hashlib
import hmac
import http.client
import json
import logging
import os
from pathlib import Path
import re
import secrets
import sqlite3
import ssl
import time

from cryptography.hazmat.primitives.ciphers.aead import AESGCM


HOSTS = {"sandbox": "sandbox.plaid.com", "production": "production.plaid.com"}
PREFIX = "/v1/plaid/"
OPERATIONS = {"start", "finish", "accounts", "sync", "remove"}
MAX_BODY = 8192
UPSTREAM_ERRORS = {
    "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION", "ITEM_LOGIN_REQUIRED",
    "PRODUCT_NOT_READY", "INVALID_LINK_TOKEN", "ITEM_NOT_FOUND", "INVALID_ACCESS_TOKEN",
    "USER_PERMISSION_REVOKED", "NO_ACCOUNTS", "INVALID_PUBLIC_TOKEN",
    "INVALID_API_KEYS", "INVALID_CLIENT_ID", "INVALID_SECRET",
}


class Problem(Exception):
    def __init__(self, code="UPSTREAM_ERROR", status=502):
        self.code, self.status = code, status


def encode(value):
    return json.dumps(value, separators=(",", ":"), allow_nan=False).encode()


def exact_float(text):
    # Never silently round an upstream monetary value when re-encoding JSON.
    value = float(text)
    if not decimal.Decimal(text).is_finite() or decimal.Decimal(str(value)) != decimal.Decimal(text):
        raise ValueError
    return value


def decode(data):
    def unique(pairs):
        obj = dict(pairs)
        if len(pairs) != len(obj):
            raise ValueError
        return obj
    obj = json.loads(data.decode("utf-8"), object_pairs_hook=unique,
                     parse_float=exact_float, parse_constant=exact_float)
    if not isinstance(obj, dict):
        raise ValueError
    return obj


def text(value):
    if not isinstance(value, str) or not value:
        raise Problem()
    return value


def optional(value):
    return None if value is None else text(value)


def number(value):
    if type(value) not in (float, int):
        raise Problem()
    return value


def boolean(value):
    if type(value) is not bool:
        raise Problem()
    return value


def array(value):
    if not isinstance(value, list):
        raise Problem()
    return value


class Plaid:
    def __init__(self, environment, client_id, secret):
        self.host = HOSTS[environment]
        self.headers = {"Content-Type": "application/json", "Accept": "application/json",
                        "Plaid-Version": "2020-09-14"}
        self.headers["PLAID-CLIENT-ID"] = client_id
        self.headers["PLAID-SECRET"] = secret
        self.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        self.tls.load_default_certs()

    def __call__(self, endpoint, **params):
        # HTTPSConnection follows neither redirects nor environment proxy settings.
        conn = http.client.HTTPSConnection(self.host, context=self.tls, timeout=20)
        try:
            conn.request("POST", endpoint, encode(params), self.headers)
            response = conn.getresponse()
            limit = 16 * 1024 * 1024 if response.status == 200 else 65536
            data = response.read(limit + 1)
            if len(data) > limit:
                raise Problem()
            reply = decode(data)
            if response.status != 200:
                if reply.get("error_type") == "RATE_LIMIT_EXCEEDED":
                    raise Problem("RATE_LIMIT_EXCEEDED", 429)
                code = reply.get("error_code")
                raise Problem(code if code in UPSTREAM_ERRORS else "UPSTREAM_ERROR")
            return reply
        except (OSError, http.client.HTTPException, ValueError):
            raise Problem() from None
        finally:
            conn.close()


class Vault:
    """A small sealed document per owner, authenticated to client ID and environment.

    An exclusive advisory lock across each operation serializes threads and processes
    including their external side effects. SQLite commits the individual checkpoints.
    """
    def __init__(self, directory, key, environment, client_id):
        self.directory = Path(directory)
        self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        info = self.directory.stat()
        if (not self.directory.is_absolute() or self.directory.is_symlink()
                or info.st_uid != os.getuid() or info.st_mode & 0o077):
            raise ValueError
        self.cipher = AESGCM(key)
        self.scope = encode(["stashed.plaid.v1", environment, client_id])
        with self.locked():
            pass  # Verify key and deployment scope before accepting traffic.

    @contextlib.contextmanager
    def locked(self):
        with (self.directory / "lock").open("ab") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with contextlib.closing(sqlite3.connect(self.directory / "state.sqlite")) as db:
                db.execute("PRAGMA synchronous=FULL")
                db.execute("CREATE TABLE IF NOT EXISTS vault (id INTEGER PRIMARY KEY CHECK(id=1), payload BLOB NOT NULL)")
                row = db.execute("SELECT payload FROM vault WHERE id=1").fetchone()
                if row:
                    payload = row[0]
                    state = decode(self.cipher.decrypt(payload[:12], payload[12:], self.scope))
                else:
                    state = {"owner": secrets.token_hex(16), "links": {}}

                def save():
                    nonce = secrets.token_bytes(12)
                    payload = nonce + self.cipher.encrypt(nonce, encode(state), self.scope)
                    with db:
                        db.execute("INSERT OR REPLACE INTO vault VALUES (1, ?)", (payload,))

                if not row:
                    save()
                yield state, save


def fingerprints(institution, accounts):
    # Plaid account IDs can change on relink. Use Link metadata before exchange
    # and account data after exchange, without banning other cards at the bank.
    result = set()
    if institution:
        for account in accounts:
            name, mask = account.get("name"), account.get("mask")
            if name and mask:
                normalized = " ".join(text(name).casefold().split())
                fields = [institution, normalized, text(mask), account.get("type"), account.get("subtype")]
                result.add(hashlib.sha256(encode(fields)).hexdigest())
            persistent = account.get("persistent_account_id")
            if persistent:
                result.add(hashlib.sha256(encode([institution, text(persistent)])).hexdigest())
    return result


def account_record(row):
    balances = row["balances"]
    return {
        "account_id": text(row["account_id"]), "name": text(row["name"]),
        "type": text(row["type"]), "subtype": optional(row.get("subtype")),
        "mask": optional(row.get("mask")),
        "balances": {
            "current": None if balances["current"] is None else number(balances["current"]),
            "iso_currency_code": optional(balances.get("iso_currency_code")),
            "unofficial_currency_code": optional(balances.get("unofficial_currency_code")),
        },
    }


def transaction(row):
    category = row.get("personal_finance_category")
    return {
        "account_id": text(row["account_id"]), "transaction_id": text(row["transaction_id"]),
        "pending_transaction_id": optional(row.get("pending_transaction_id")),
        "amount": number(row["amount"]), "pending": boolean(row["pending"]),
        "name": text(row["name"]), "merchant_name": optional(row.get("merchant_name")),
        "iso_currency_code": optional(row.get("iso_currency_code")),
        "unofficial_currency_code": optional(row.get("unofficial_currency_code")),
        "date": text(row["date"]),
        "personal_finance_category": None if category is None else {
            "primary": text(category["primary"]), "detailed": optional(category.get("detailed"))
        },
    }


def sync_page(reply):
    cursor = reply["next_cursor"]
    if not isinstance(cursor, str):
        raise Problem()
    return {
        "added": [transaction(row) for row in array(reply["added"])],
        "modified": [transaction(row) for row in array(reply["modified"])],
        "removed": [{"transaction_id": text(row["transaction_id"]),
                     "account_id": optional(row.get("account_id"))} for row in array(reply["removed"])],
        "has_more": boolean(reply["has_more"]), "next_cursor": cursor,
        "transactions_update_status": optional(reply.get("transactions_update_status")),
    }


class Relay:
    def __init__(self, environment, bearer, vault, plaid):
        if environment not in HOSTS or not re.fullmatch(r"[A-Za-z0-9_-]{43,256}", bearer):
            raise ValueError
        self.environment = environment
        self.authorization = ("Bearer " + bearer).encode()
        self.vault = vault
        self.plaid = plaid

    def start(self, state, save):
        links = state["links"]
        now = time.time()
        for key, record in list(links.items()):
            if record.get("until", now + 1) <= now:
                del links[key]
        if len(links) >= 100:
            raise Problem("LINK_LIMIT", 409)
        session = self.plaid("/link/token/create", client_name="Stashed", language="en",
                             country_codes=["US"], products=["transactions"],
                             user={"client_user_id": state["owner"]}, transactions={"days_requested": 730},
                             hosted_link={"url_lifetime_seconds": 1800})
        url = text(session["hosted_link_url"])
        if not re.fullmatch(r"https://secure\.plaid\.com/hl/[A-Za-z0-9_-]+", url):
            raise Problem()
        handle = secrets.token_urlsafe(32)
        links[handle] = {"status": "pending", "token": text(session["link_token"]), "until": now + 3600}
        save()
        return {"link_id": handle, "url": url}

    def revoke(self, record):
        try:
            self.plaid("/item/remove", access_token=record["access"])
        except Problem as exc:
            if exc.code != "ITEM_NOT_FOUND":
                raise

    def read_accounts(self, record):
        data = self.plaid("/accounts/get", access_token=record["access"])
        item = data["item"]
        if text(item["item_id"]) != record["item"]:
            raise Problem()
        rows = array(data["accounts"])
        if not rows:
            raise Problem("NO_ACCOUNTS")
        return item, rows

    def accounts(self, record, handle):
        item, rows = self.read_accounts(record)
        institution = text(item["institution_id"])
        name = item.get("institution_name")
        if not name:
            bank = self.plaid("/institutions/get_by_id", institution_id=institution,
                              country_codes=["US"])["institution"]
            if bank["institution_id"] != institution:
                raise Problem()
            name = bank["name"]
        # The app needs a stable namespace for hashing accounts, never
        # Plaid's own Item identifier. Reuse the owner's random link handle.
        return {"item": {"item_id": handle, "institution_id": institution,
                         "institution_name": text(name)},
                "accounts": [account_record(row) for row in rows]}

    def finish(self, handle, links, save):
        record = links[handle]
        if record["status"] == "ready":
            return {"ready": True}
        if record["status"] == "duplicate":
            raise Problem("DUPLICATE_ITEM", 409)
        if record["status"] == "exchanging":
            # An uncertain single-use token exchange needs operator investigation.
            raise Problem("EXCHANGE_UNCERTAIN", 409)

        seen = {fp for other in links.values() for fp in other.get("fingerprints", [])}

        def duplicate():
            links[handle] = {"status": "duplicate", "until": time.time() + 3600}
            save()
            raise Problem("DUPLICATE_ITEM", 409)

        if record["status"] == "pending":
            if time.time() >= record["until"]:
                raise Problem("INVALID_LINK_TOKEN", 410)
            details = self.plaid("/link/token/get", link_token=record["token"])
            results = [item for session in array(details.get("link_sessions") or [])
                       for item in array((session.get("results") or {}).get("item_add_results") or [])]
            if not results:
                return {"ready": False}
            if len(results) != 1:
                raise Problem()
            candidate = results[0]
            bank = (candidate.get("institution") or {}).get("institution_id")
            if seen.intersection(fingerprints(bank, candidate.get("accounts") or [])):
                duplicate()
            public = text(candidate["public_token"])
            # Do not exchange twice even if the process exits during the request.
            record.clear()
            record["status"] = "exchanging"
            save()
            exchanged = self.plaid("/item/public_token/exchange", public_token=public)
            item = text(exchanged["item_id"])
            if any(other.get("item") == item for other in links.values()):
                duplicate()  # Do not revoke a preexisting Item.
            record.update(status="checking", item=item, access=text(exchanged["access_token"]))
            save()  # Later lookups may time out. Retain the token for retry/removal.

        if record["status"] == "checking":
            item, rows = self.read_accounts(record)
            marks = fingerprints(text(item["institution_id"]), rows)
            if marks.intersection(seen):
                record["status"] = "revoking"
            else:
                record.update(status="ready", fingerprints=sorted(marks))
            save()
        if record["status"] == "revoking":
            self.revoke(record)
            duplicate()
        if record["status"] != "ready":
            raise Problem()
        return {"ready": True}

    def operate(self, action, payload):
        if type(payload.get("environment")) is not str or payload["environment"] != self.environment:
            raise Problem("ENVIRONMENT_MISMATCH", 409)
        expected = {"environment"}
        handle = payload.get("link_id")
        if action != "start":
            expected.add("link_id")
            if not isinstance(handle, str) or not re.fullmatch(r"[A-Za-z0-9_-]{43}", handle):
                raise Problem("BAD_REQUEST", 400)
        cursor = payload.get("cursor")
        if action == "sync":
            expected.add("cursor")
            if cursor is not None and (not isinstance(cursor, str) or len(cursor) > 4096):
                raise Problem("BAD_REQUEST", 400)
        if payload.keys() - expected:
            raise Problem("BAD_REQUEST", 400)

        with self.vault.locked() as (state, save):
            if action == "start":
                return self.start(state, save)
            links = state["links"]
            record = links.get(handle)
            if action == "remove":
                if record is not None:
                    if record["status"] == "exchanging":
                        raise Problem("EXCHANGE_UNCERTAIN", 409)
                    if "access" in record:
                        self.revoke(record)
                    del links[handle]
                    save()
                return {}
            if not record:
                raise Problem("LINK_NOT_FOUND", 404)
            if action == "finish":
                return self.finish(handle, links, save)
            if record["status"] != "ready":
                raise Problem("LINK_NOT_READY", 409)
            if action == "accounts":
                return self.accounts(record, handle)
            params = {"access_token": record["access"], "count": 500}
            if cursor is not None:
                params["cursor"] = cursor
            return sync_page(self.plaid("/transactions/sync", **params))

    def dispatch(self, env):
        supplied = env.get("HTTP_AUTHORIZATION", "").encode()
        if not hmac.compare_digest(self.authorization, supplied):
            raise Problem("UNAUTHORIZED", 401)
        path = env["PATH_INFO"]
        if (env["REQUEST_METHOD"] != "POST" or env.get("QUERY_STRING") or env.get("HTTP_ORIGIN")
                or path not in {PREFIX + action for action in OPERATIONS}):
            raise Problem("BAD_REQUEST", 400)
        if env.get("CONTENT_TYPE", "").partition(";")[0].strip().lower() != "application/json":
            raise Problem("BAD_REQUEST", 415)
        try:
            size = int(env.get("CONTENT_LENGTH") or 0)
            if not 0 < size <= MAX_BODY:
                raise ValueError
            data = env["wsgi.input"].read(size)
            if len(data) != size:
                raise ValueError
            payload = decode(data)
        except (ValueError, RecursionError):
            raise Problem("BAD_REQUEST", 400) from None
        return self.operate(path[len(PREFIX):], payload)

    def __call__(self, env, respond):
        try:
            data = encode(self.dispatch(env))
            status = 200
        except Problem as exc:
            status, data = exc.status, encode({"error": exc.code})
        except Exception:
            # Never copy exceptions, paths, upstream messages or data into logs or responses.
            status, data = 500, encode({"error": "INTERNAL_ERROR"})
        respond(f"{status} {http.client.responses[status]}", [
            ("Content-Type", "application/json"), ("Content-Length", str(len(data))),
            ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff")])
        return [data]


def decode_key(key):
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", key):
        raise ValueError
    raw = base64.urlsafe_b64decode(key + "=")
    if base64.urlsafe_b64encode(raw).decode().rstrip("=") != key:
        raise ValueError
    return raw


def from_environment(env, *, existing=False):
    environment = env["PLAID_ENVIRONMENT"]
    client_id, secret = env["RELAY_CLIENT_ID"], env["RELAY_CLIENT_SECRET"]
    bearer, key = env["STASHED_PLAID_BEARER"], env["STASHED_PLAID_KEY"]
    if (environment not in HOSTS or len({key, bearer, client_id, secret}) != 4
            or any(not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", value) for value in (client_id, secret))):
        raise ValueError
    directory = Path(env["STASHED_PLAID_STATE"])
    root = Path(__file__).resolve().parent
    if root.name == "Plaid" and root.parent.name == "Tools":
        root = root.parent.parent
    if directory.resolve().is_relative_to(root) or directory.resolve() != directory:
        raise ValueError
    if existing and not (directory / "state.sqlite").is_file():
        raise ValueError
    if not re.fullmatch(r"[A-Za-z0-9_-]{43,256}", bearer):
        raise ValueError
    vault = Vault(directory, decode_key(key), environment, client_id)
    return Relay(environment, bearer, vault, Plaid(environment, client_id, secret))


if __name__ == "__main__":
    from waitress import serve
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    try:
        application = from_environment(os.environ)
        serve(application, host="127.0.0.1", port=int(os.environ.get("PORT", "8765")),
              max_request_body_size=MAX_BODY, max_request_header_size=8192,
              connection_limit=32, channel_timeout=60, expose_tracebacks=False)
    except Exception:
        raise SystemExit("Plaid relay unavailable. Check configuration, state and listener.") from None
