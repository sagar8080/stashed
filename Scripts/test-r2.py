import os
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch

r2 = runpy.run_path(str(Path(__file__).with_name("publish-r2.py")))


class DistributionTests(unittest.TestCase):
    def test_custom_domain_only(self):
        args = ("1.1.0", "7", "b" * 32, "stashed-test")
        end, prefix, origin = r2["destination"](*args, "downloads.example.org")
        self.assertEqual(prefix, "v1.1.0/7/")
        self.assertEqual(origin, "https://downloads.example.org/")
        for host in ("localhost", "x.r2.dev", "example.org/a", "https://example.org", "a:80", "me@example.org"):
            with self.assertRaises(SystemExit):
                r2["destination"](*args, host)

    def test_file_scope_and_credentials(self):
        with patch("subprocess.run") as run, patch.dict(os.environ, AWS_SECRET_ACCESS_KEY="test", AWS_PROFILE="other"):
            with self.assertRaises(SystemExit):
                r2["upload"]("endpoint", "bucket", "bad/source.commit", Path("source.commit"))
            run.assert_not_called()
            r2["upload"]("endpoint", "bucket", "v1.0.0/1/Stashed.zip", Path("Stashed.zip"))
            args = run.call_args.args[0]
            self.assertIn("--if-none-match", args)
            self.assertEqual(args[args.index("--profile")+1], "stashed-r2")
            self.assertNotIn("AWS_SECRET_ACCESS_KEY", run.call_args.kwargs["env"])
            self.assertNotIn("AWS_PROFILE", run.call_args.kwargs["env"])


if __name__ == "__main__":
    unittest.main()
