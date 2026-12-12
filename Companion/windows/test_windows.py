"""Exercise the actual IPA without contacting Apple or altering an iPhone."""
import hashlib
import io
from types import SimpleNamespace
from contextlib import closing
import http.client
import json
import os
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from windows_app import certificate_report
from windows_engine import (IPA, SELF, WindowsEngine, Rejected, CertificateError, Worker, bridge, identity, private,
                            original_rights, read_bundle, safe_name)


class Tests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.engine = WindowsEngine("ABCDEFGHIJ", "0"*24, None)

    def test_certificate_report(self):
        row = dict(machine="Sideloadly", active=True, matching=False, expiry=2_000_000_000)
        info = dict(local=True, entries=[row])
        report = certificate_report(info)
        self.assertIn("autre clé", report)
        self.assertNotIn("limite atteinte", report.lower())
        self.assertIn("Sideloadly", report)
        row.update(machine="", matching=True)
        self.assertIn("Réessaie", certificate_report(info))
        row["active"] = False
        self.assertNotIn("Réessaie", certificate_report(info))
        self.assertIn("illisibles", certificate_report(dict(local=False, entries=[dict(unreadable=True)])))

    def test_certificate_errors_safe_and_scoped(self):
        worker = Worker.__new__(Worker)
        worker.lock = threading.Lock()
        messages = [{"apple_code":1234}, {"error":"cert_request","raw":"PRIVATE"},
                    {"error":"cert_read"}, {"error":"cert_quota"}]
        worker.process = SimpleNamespace(stdin=io.StringIO(), stdout=io.StringIO(
            "".join(json.dumps(message)+"\n" for message in messages)))
        for expected in ["Apple 1234", "cert_read", "Apple 7460"]:
            with self.assertRaises(CertificateError) as caught:
                worker.call("certificates", team="ABCDEFGHIJ")
            text = str(caught.exception)
            self.assertIn(expected, text)
            self.assertNotIn("PRIVATE", text)
            if expected != "Apple 1234":
                self.assertNotIn("1234", text)

    def test_certificate_inspection_requires_login(self):
        worker = Worker()
        self.addCleanup(worker.close)
        with self.assertRaisesRegex(Rejected, "Session Apple"):
            worker.call("certificates", team="ABCDEFGHIJ")

    def test_identity(self):
        path = self.root / "vault"
        first = identity("192.168.3.2", path)
        self.assertNotIn(first["token"].encode(), path.read_bytes())
        self.assertNotIn(b"PRIVATE KEY", path.read_bytes())
        self.assertEqual(first, identity("192.168.3.2", path))
        self.assertNotEqual(first["token"], identity("192.168.3.2", path, True)["token"])

    def test_names(self):
        for name in ("..", "com1.bin", "LPT2", "file:stream", "trailing ", "aux", "c:\\a", "foo.", "../a"):
            self.assertFalse(safe_name(name))
        self.assertTrue(safe_name("LunaStore"))
        for ip in ("127.0.0.1", "169.254.0.1", "8.8.8.8", "172.32.0.1"):
            self.assertFalse(private(ip))
        self.assertTrue(private("172.31.0.1"))

    def test_substitution(self):
        other = self.root / "different.ipa"
        other.write_bytes(IPA.read_bytes())
        with zipfile.ZipFile(other, "a") as z:
            z.writestr("Payload/LunaStore.app/changed", b"changed")
        with self.assertRaisesRegex(Rejected, "Unknown LunaStore"):
            self.engine.prepare(other, self.root)

    def test_offline_signing(self):
        app, plan = self.engine.prepare(IPA, self.root)
        self.engine.rewrite(app, plan)
        self.assertEqual((app / "LunaSeed.ipa").read_bytes(), IPA.read_bytes())
        info = read_bundle(app)
        self.assertEqual(info["CFBundleIdentifier"], "ls.abcdefghij." + SELF)
        self.assertIn(info["CFBundleIdentifier"] + ".refresh", info["BGTaskSchedulerPermittedIdentifiers"])
        subprocess.run(["cargo", "test", "--locked", "--release", "--", "--ignored"],
                       env=dict(os.environ, LUNA_TEST_APP=str(app.resolve())),
                       cwd=Path(__file__).resolve().parent, check=True)
        self.assertEqual(original_rights(app / "LunaStore"), [])
        self.assertIn(b"LunaSeed.ipa", (app / "_CodeSignature/CodeResources").read_bytes())

    def test_bad_image(self):
        broken = self.root / "broken"
        broken.write_bytes(bytes(1024))
        with self.assertRaisesRegex(Rejected, "ARM64"):
            original_rights(broken)

    def test_https_review_only(self):
        # Loopback only. No driver, signing or external connection.
        from unittest.mock import patch
        with patch("windows_engine.private", return_value=True):
            server, code = bridge(self.engine, "127.0.0.1", storage=self.root, port=0)
        self.addCleanup(server.server_close)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.shutdown)
        _, pin, token = code.split("|")
        vault = next(self.root.glob("*.dpapi"))
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cadata=identity("127.0.0.1", vault)["cert"])

        def call(verb, route, headers, body=None):
            with closing(http.client.HTTPSConnection(*server.server_address, context=context, timeout=10)) as conn:
                conn.connect()
                self.assertEqual(pin, hashlib.sha256(conn.sock.getpeercert(binary_form=True)).hexdigest())
                conn.request(verb, route, body, headers)
                response = conn.getresponse()
                return response.status, json.loads(response.read())

        self.assertEqual(call("GET", "/status", {})[0], 401)
        body = IPA.read_bytes()
        headers = {"Authorization": "Bearer " + token, "X-SHA256": hashlib.sha256(body).hexdigest()}
        status, review = call("POST", "/review", headers, body)
        self.assertEqual(status, 200)
        self.assertEqual(review["stage"], "review")
        self.assertEqual(review["parts"][0]["target"], "ls.abcdefghij." + SELF)
        self.assertNotIn("extra", review["parts"][0])
        self.assertEqual(call("DELETE", "/jobs/" + review["id"], headers)[1]["stage"], "cancelled")


if __name__ == "__main__":
    unittest.main()
