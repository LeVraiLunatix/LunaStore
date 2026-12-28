import plistlib
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "Tools"))
from publish_release import source


class Release(unittest.TestCase):
    def test_source_matches_the_ipa(self):
        with tempfile.TemporaryDirectory() as folder:
            ipa = Path(folder) / "LunaStore.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                archive.writestr("Payload/LunaStore.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": "app.lunastore.lunastore", "CFBundleShortVersionString": "2.0",
                    "CFBundleVersion": "17", "MinimumOSVersion": "26.0"}))
            release = source(ipa, "notes")["apps"][0]["versions"][0]
            self.assertEqual((release["version"], release["buildVersion"], release["size"]),
                             ("2.0", "17", ipa.stat().st_size))
            self.assertTrue(release["downloadURL"].endswith("/v2.0-17/LunaStore.ipa"))
            self.assertEqual(len(release["sha256"]), 64)


if __name__ == "__main__":
    unittest.main()
