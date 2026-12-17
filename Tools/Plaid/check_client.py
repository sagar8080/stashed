"""Run the Swift contract test against an in-process, synthetic Plaid service."""
import logging
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import threading

from wsgiref.simple_server import WSGIRequestHandler, make_server
import server
from test_server import SimulatedBank


class QuietHandler(WSGIRequestHandler):
    def log_message(self, *args):
        pass


def check():
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    package = Path(__file__).resolve().parents[2] / "Packages" / "FinanceIntegrations"
    with tempfile.TemporaryDirectory(prefix="stashed-contract-") as tmp:
        key = secrets.token_urlsafe(32)
        vault = server.Vault(Path(tmp) / "state", secrets.token_bytes(32), "sandbox", "test")
        relay = server.Relay("sandbox", key, vault, SimulatedBank())
        listener = make_server("127.0.0.1", 0, relay, handler_class=QuietHandler)
        thread = threading.Thread(target=listener.serve_forever, daemon=True)
        thread.start()
        try:
            env = {name: value for name, value in os.environ.items()
                   if not name.upper().startswith(("STASHED_", "PLAID_", "RELAY_CLIENT_"))}
            env.update(STASHED_TEST_BEARER=key, STASHED_SIMULATOR_PORT=str(listener.server_port))
            subprocess.run(["swift", "test", "--package-path", str(package), "--scratch-path", tmp + "/swift",
                            "--filter", "plaidLoopbackContract"], env=env, check=True)
        finally:
            listener.shutdown()
            listener.server_close()
            thread.join()


if __name__ == "__main__":
    check()
