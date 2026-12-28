"""Publishes a CI build of LunaStore so installed copies can update themselves.

    python Tools/publish_release.py path/to/LunaStore.ipa "What changed"

The public repository only holds the app and source.json, never the code.
"""
import hashlib, json, plistlib, subprocess, sys, tempfile, zipfile
from datetime import datetime, timezone
from pathlib import Path

REPO = "LeVraiLunatix/lunastore-releases"


def source(ipa: Path, notes: str) -> dict:
    with zipfile.ZipFile(ipa) as archive:
        info = plistlib.loads(archive.read("Payload/LunaStore.app/Info.plist"))
    assert info["CFBundleIdentifier"] == "app.lunastore.lunastore"
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    return {"name": "LunaStore", "identifier": "app.lunastore.source", "apps": [{
        "name": "LunaStore", "bundleIdentifier": info["CFBundleIdentifier"], "developerName": "Lunatix",
        "localizedDescription": "LunaStore",
        "versions": [{
            "version": version, "buildVersion": build,
            "date": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "localizedDescription": notes, "minOSVersion": info["MinimumOSVersion"],
            "downloadURL": f"https://github.com/{REPO}/releases/download/v{version}-{build}/LunaStore.ipa",
            "size": ipa.stat().st_size, "sha256": hashlib.sha256(ipa.read_bytes()).hexdigest()}]}]}


if __name__ == "__main__":
    ipa, notes = Path(sys.argv[1]), sys.argv[2]
    assert ipa.name == "LunaStore.ipa", "The download address expects a file named LunaStore.ipa"
    data = source(ipa, notes)
    release = data["apps"][0]["versions"][0]
    tag = f"v{release['version']}-{release['buildVersion']}"
    with tempfile.TemporaryDirectory() as folder:
        manifest = Path(folder) / "source.json"
        manifest.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        subprocess.run(["gh", "release", "create", tag, str(ipa), str(manifest), "--repo", REPO,
                        "--title", f"LunaStore {release['version']} ({release['buildVersion']})",
                        "--notes", notes, "--latest"], check=True)
    print(tag, release["sha256"])
