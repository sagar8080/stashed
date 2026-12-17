"""Offline operator tools. Never print tokens, handles, paths or account metadata."""
import os
import sys

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from server import decode_key, from_environment


def rotate(vault, replacement):
    new_cipher = AESGCM(decode_key(replacement))
    with vault.locked() as (_, save):
        vault.cipher = new_cipher
        save()


def revoke_all(relay):
    with relay.vault.locked() as (state, save):
        links = state["links"]
        for handle, record in list(links.items()):
            if record["status"] == "exchanging":
                raise RuntimeError
            if "access" in record:
                relay.revoke(record)
            del links[handle]
            save()  # Preserve progress independently of the next institution.


def run(args, env):
    if args not in (["rotate-key"], ["revoke-all", "--confirm"], ["forget-uncertain", "--confirm"]):
        raise SystemExit("Expected rotate-key, revoke-all --confirm, or forget-uncertain --confirm")
    relay = from_environment(env, existing=True)
    if args[0] == "rotate-key":
        replacement = env["STASHED_NEXT_KEY"]
        if replacement in (env["STASHED_PLAID_KEY"], env["STASHED_PLAID_BEARER"],
                           env["RELAY_CLIENT_ID"], env["RELAY_CLIENT_SECRET"]):
            raise ValueError
        rotate(relay.vault, replacement)
    elif args[0] == "revoke-all":
        revoke_all(relay)
    else:
        # Only after the operator has verified remote revocation with Plaid.
        with relay.vault.locked() as (state, save):
            state["links"] = {k: v for k, v in state["links"].items() if v["status"] != "exchanging"}
            save()


if __name__ == "__main__":
    os.umask(0o077)
    try:
        run(sys.argv[1:], os.environ)
    except Exception:
        raise SystemExit("Operation incomplete. Check deployment settings and Plaid Item status before retrying.") from None
