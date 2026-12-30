"""Publishes a CI build of LunaStore so installed copies can update themselves.

    python Tools/publish_release.py path/to/LunaStore.ipa "What changed"

The public repository only holds the built apps and source.json, never the code. Every release
carries the Windows zip, or the "latest" download link of the website would break.
"""
import hashlib, json, os, plistlib, subprocess, sys, tempfile, zipfile
from datetime import datetime, timezone
from pathlib import Path

REPO = "LeVraiLunatix/lunastore-releases"
ROOT = Path(__file__).resolve().parent.parent
SCREENSHOTS = "https://raw.githubusercontent.com/LeVraiLunatix/LunaStore/main/Docs/screenshots/"
COMPANION = ROOT / "Companion" / "windows"
README = """LunaStore pour Windows

1. Gardez LunaStore.exe et LunaStore.ipa dans le même dossier.
2. Ouvrez « Appareils Apple » (Microsoft Store), branchez l'iPhone, touchez « Faire confiance ».
3. Ouvrez LunaStore.exe. Le programme n'est pas signé : si Windows l'arrête, cliquez sur
   « Informations complémentaires » puis « Exécuter quand même ».
4. Choisissez l'iPhone, connectez votre compte Apple, cliquez sur « Installer ».

Le mot de passe n'est pas enregistré. La connexion passe aussi par le service Anisette tiers
mac-ani.jkcoxson.com. LunaStore n'est pas affilié à Apple.
"""


def build_companion() -> Path:
    """The Windows program, without this PC's folder names or a need for the VC++ runtime."""
    home = Path.home()
    flags = [f"--remap-path-prefix={home}=home", f"--remap-path-prefix={ROOT}=luna",
             "-Ctarget-feature=+crt-static", "-Clink-arg=/PDBALTPATH:%_PDB%"]
    subprocess.run(["cargo", "build", "--release", "--features", "gui"], cwd=COMPANION, check=True,
                   env=os.environ | {"CARGO_ENCODED_RUSTFLAGS": "\x1f".join(flags)})
    exe = COMPANION / "target" / "release" / "luna-worker.exe"
    data = exe.read_bytes()
    for private in (f"Users\\{home.name}", f"Users/{home.name}"):
        assert private.encode() not in data, "The program still names this PC's user folder"
    return exe


def notices() -> str:
    """The licence texts of the libraries built into the Windows program."""
    meta = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--features", "gui",
         "--filter-platform", "x86_64-pc-windows-msvc"],
        cwd=COMPANION, check=True, capture_output=True).stdout)
    used = {node["id"] for node in meta["resolve"]["nodes"]}
    parts = ["LunaStore is free software under the AGPL 3.0 licence, and LunaStore.ipa includes "
             "LiveContainer under the same licence. Source code: https://github.com/LeVraiLunatix/LunaStore\n",
             "LunaStore for Windows includes these libraries, unmodified. "
             "Source code: https://crates.io/crates/NAME/VERSION\n"]
    for package in sorted(meta["packages"], key=lambda p: (p["name"], p["version"])):
        if package["id"] not in used or package["name"] == "luna-worker":
            continue
        texts = [f.read_text(encoding="utf-8", errors="replace")
                 for f in sorted(Path(package["manifest_path"]).parent.iterdir())
                 if f.is_file() and f.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE"))]
        parts.append(f"=== {package['name']} {package['version']} ({package['license']}) ===\n" + "\n".join(texts))
    return "\n".join(parts)


def windows_zip(ipa: Path, folder: Path) -> Path:
    exe, target = build_companion(), folder / "LunaStore-Windows.zip"
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.write(exe, "LunaStore.exe")
        archive.write(ipa, "LunaStore.ipa")
        archive.writestr("LISEZ-MOI.txt", README.replace("\n", "\r\n"))
        archive.writestr("LICENCES.txt", notices())
    return target


def source(ipa: Path, notes: str) -> dict:
    with zipfile.ZipFile(ipa) as archive:
        info = plistlib.loads(archive.read("Payload/LunaStore.app/Info.plist"))
    assert info["CFBundleIdentifier"] == "app.lunastore.lunastore"
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    return {"name": "LunaStore", "identifier": "app.lunastore.source", "apps": [{
        "name": "LunaStore", "bundleIdentifier": info["CFBundleIdentifier"], "developerName": "Lunatix",
        "localizedDescription": "LunaStore",
        "screenshotURLs": [SCREENSHOTS + image.name for image in sorted((ROOT / "Docs" / "screenshots").glob("*.png"))],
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
        subprocess.run(["gh", "release", "create", tag, str(ipa), str(manifest),
                        str(windows_zip(ipa, Path(folder))), "--repo", REPO,
                        "--title", f"LunaStore {release['version']} ({release['buildVersion']})",
                        "--notes", notes, "--latest"], check=True)
    print(tag, release["sha256"])
