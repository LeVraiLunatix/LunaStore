import hashlib
import http.client
import io
import json
import plistlib
import ssl
import stat
import subprocess
import tempfile
import threading
import time
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from engine import Engine, Rejected, extract, inspect
from server import serve


def fixture(extra=None):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w") as archive:
        for folder, suffix in (("Main.app", ""), ("Main.app/PlugIns/Widget.appex", ".widget")):
            archive.writestr(f"Payload/{folder}/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": "test.host" + suffix, "CFBundleExecutable": "App",
                "NSCameraUsageDescription": "Photo"}))
            archive.writestr(f"Payload/{folder}/App", b"fixture")
        if extra is not None:
            archive.writestr(extra, b"../data")
    return stream.getvalue()


class EngineTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.ipa = self.root / "a.ipa"

    def test_paths(self):
        for name in ("../file", "Payload/../../file", "C:/file", "/root", "p\\file",
                     "Payload/main.app/APP", "x/./y"):
            with self.subTest(name=name), self.assertRaises(Rejected):
                self.ipa.write_bytes(fixture(name).replace(b"p/file", b"p\\file"))
                extract(self.ipa, self.root / str(len(name)) / hashlib.sha256(name.encode()).hexdigest())

    def test_link(self):
        item = zipfile.ZipInfo("Payload/link")
        item.external_attr = (stat.S_IFLNK | 0o777) << 16
        self.ipa.write_bytes(fixture(item))
        with self.assertRaises(Rejected):
            extract(self.ipa, self.root)

    @patch("engine.run", return_value=b"")
    def test_plan(self, _):
        self.ipa.write_bytes(fixture())
        plan = inspect(extract(self.ipa, self.root), "com.luna")
        self.assertEqual(plan[1]["target"], "com.luna.apps.test.host.widget")
        self.assertEqual(plan[0]["privacy"], ["NSCameraUsageDescription"])

    def test_profile_selection(self):
        with self.assertRaises(Rejected):
            Engine("bad", "xyz", "test.host")

    @patch("engine.run", return_value=b"")
    def test_self_update_requires_local_approval(self, _):
        self.ipa.write_bytes(fixture())
        app = extract(self.ipa, self.root)
        info = app / "Info.plist"
        data = plistlib.loads(info.read_bytes())
        data["CFBundleIdentifier"] = "com.luna.lunastore"
        info.write_bytes(plistlib.dumps(data))
        with self.assertRaisesRegex(Rejected, "locally approved"):
            inspect(app, "com.luna")

    def test_signing_order_and_receipt(self):
        engine = Engine("ABCDEFGHIJ", "0"*24, "com.luna")
        self.ipa.write_bytes(fixture())
        with patch("engine.run", return_value=b""):
            app, plan = engine.prepare(self.ipa, self.root)
        framework = app / "Frameworks" / "Lib.framework"
        framework.mkdir(parents=True)
        profile = self.root / "profile"
        profile.write_bytes(b"fixture")
        signed = []
        def commands(*args, **kwargs):
            if "--force" in args:
                signed.append(args[-1])
            if "devicectl" in args:
                args[-1].write_text(json.dumps({"info": {"outcome": "success"},
                    "result": {"installedApplications": [{"bundleID": "com.luna.apps.test.host"}]}}))
        stages = []
        with patch.object(engine, "provision", return_value=(profile, {}, "A"*40, 2000000000, "test")), \
                patch("engine.run", side_effect=commands):
            receipt = engine.install(app, plan, self.root, stages.append)
        self.assertEqual(stages, ["provision", "sign", "package", "install"])
        self.assertIn(framework, signed[:-1])
        self.assertIn(app / "PlugIns/Widget.appex", signed[:-1])
        self.assertEqual(signed[-1], app)
        self.assertEqual(receipt["profiles"][0]["id"], "com.luna.apps.test.host")
        with zipfile.ZipFile(self.root / "Signed.ipa") as archive:
            self.assertEqual(archive.read("Payload/Main.app/embedded.mobileprovision"), b"fixture")
            self.assertEqual(plistlib.loads(archive.read("Payload/Main.app/Info.plist"))["CFBundleIdentifier"],
                             "com.luna.apps.test.host")

    @patch("engine.run", return_value=b"")
    def test_https_review(self, _):
        key, cert = self.root / "key.pem", self.root / "cert.pem"
        subprocess.run(["openssl", "req", "-x509", "-nodes", "-newkey", "rsa:2048",
                        "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1", "-keyout", key, "-out", cert],
                       check=True, capture_output=True)
        engine = Engine("ABCDEFGHIJ", "0"*24, "com.luna")
        server = serve(("127.0.0.1", 0), engine, cert, key, "testing")
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

        def req(verb, uri, data=b"", token="testing", digest=None):
            client = http.client.HTTPSConnection("127.0.0.1", server.server_port,
                context=ssl.create_default_context(cafile=str(cert)))
            client.request(verb, uri, data, {"Authorization": "Bearer " + token,
                           "X-SHA256": digest or hashlib.sha256(data).hexdigest()})
            reply = client.getresponse()
            result = reply.status, json.loads(reply.read())
            client.close()
            return result

        self.assertEqual(req("GET", "/status", token="bad")[0], 401)
        self.assertEqual(req("POST", "/review", fixture(), digest="a"*64)[0], 422)
        status, review = req("POST", "/review", fixture())
        self.assertEqual(status, 200)
        self.assertEqual(review["stage"], "review")
        self.assertEqual(req("POST", "/review", fixture())[0], 409)
        self.assertEqual(req("DELETE", "/jobs/" + review["id"])[1]["stage"], "cancelled")
        job = "/jobs/" + req("POST", "/review", fixture())[1]["id"]
        with patch.object(engine, "install", side_effect=Rejected("device offline")) as install:
            req("POST", job)
            for _ in range(50):
                result = req("GET", job)[1]
                if result["stage"] == "failed":
                    break
                time.sleep(0.01)
            self.assertEqual(result["error"], "device offline")
            req("POST", job)
            install.assert_called_once()
            self.assertNotIn("receipt", result)


if __name__ == "__main__":
    unittest.main()

