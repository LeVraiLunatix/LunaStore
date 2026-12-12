"""Optional public integration fixtures, used only in tests. No IPA execution."""
import json
from pathlib import Path
import re
import subprocess
import sys

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
root = Path(__file__).resolve().parents[1]
urls = re.findall(r'"(https://[^"]+/source.json)"',
                  (root / "Core/Networking/Catalog.swift").read_text(encoding="utf-8"))
if len(urls) != 2:
    raise SystemExit("Check default sources")
for name, url in zip(("Sona", "Drivecord"), urls):
    def fetch(uri, extension, limit):
        dest = out / (name + extension)
        subprocess.run(["curl", "--proto", "=https", "--proto-redir", "=https", "-fsSL",
                        "--max-filesize", str(limit), "--output", dest, "--", uri], check=True)
        return dest
    source = fetch(url, ".json", 8388608)
    version = json.loads(source.read_bytes())["apps"][0]["versions"][0]
    asset = version["downloadURL"]
    if not asset.startswith(("https://github.com/trysona/sona/releases/download/",
                             "https://github.com/LeVraiLunatix/drivecord-releases/releases/download/")):
        raise SystemExit("Review changed asset host and path")
    ipa = fetch(asset, ".ipa", 1024**3)
    if ipa.stat().st_size != version["size"]:
        raise SystemExit("Size mismatch")
    print(name, version["version"], ipa.stat().st_size)
