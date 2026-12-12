"""Interactive setup, run from a private Terminal on the Mac."""
import argparse
import json
from pathlib import Path
import re
import sys
import subprocess

from engine import run, Rejected, BUNDLE


def choose(title, pairs):
    if not pairs:
        raise Rejected(title + " unavailable")
    for i, (_, label) in enumerate(pairs, 1):
        print(f"  {i}. {label}")
    while True:
        picked = input(title + " [1] > ").strip() or "1"
        if picked.isdigit() and 1 <= int(picked) <= len(pairs):
            return pairs[int(picked)-1][0]


def setup():
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-ipa", type=Path)
    parser.add_argument("--capabilities", type=Path)
    opts = parser.parse_args()
    if sys.platform != "darwin" or sys.version_info < (3, 11):
        raise Rejected("macOS, Xcode 26 and Python 3.11+ required")
    print(run("xcodebuild", "-version").decode().strip())
    host = run("scutil", "--get", "LocalHostName").decode().strip() + ".local"
    devices = json.loads(run("xcrun", "xcdevice", "list", "--timeout", "8"))
    phones = [(d["identifier"], f"{d['name']} · …{d['identifier'][-6:]}")
              for d in devices if not d.get("simulator") and d.get("available")
              and d.get("platform") == "com.apple.platform.iphoneos"]
    device = choose("iPhone", phones)
    print("Use the Team ID in Xcode. The last part of a certificate name can be a different ID.")
    team = input("Team ID > ").strip().upper()
    if not re.fullmatch("[A-Z0-9]{10}", team):
        raise Rejected("Invalid team")
    namespace = input("LunaStore bundle ID without the final .lunastore > ").strip()
    if not BUNDLE.fullmatch(namespace):
        raise Rejected("Invalid namespace")
    args = [sys.executable, str(Path(__file__).with_name("server.py")), "--host", host,
            "--team", team, "--device", device, "--namespace", namespace]
    if opts.self_ipa:
        args += ["--self-ipa", str(opts.self_ipa.resolve(strict=True))]
    if opts.capabilities:
        args += ["--capabilities", str(opts.capabilities.resolve(strict=True))]
    print(f"{host} · {team} · {namespace} · …{device[-6:]}")
    if input("Start HTTPS service on this private network? [y/N] ").strip().lower() in ("y", "o", "yes", "oui"):
        return subprocess.call(args)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(setup())
    except Rejected as exc:
        sys.exit(str(exc))
