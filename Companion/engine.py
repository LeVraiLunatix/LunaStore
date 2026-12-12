"""Local signing worker. All incoming files are untrusted."""
from __future__ import annotations

import hashlib
import json
import plistlib
import re
import shutil
import stat
import subprocess
import unicodedata
import zipfile
from datetime import datetime, timezone
from pathlib import Path

MAX_IPA = 1024**3
MAX_EXPANDED = 3 * MAX_IPA
BUNDLE = re.compile(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")
BASE = {"application-identifier", "com.apple.developer.team-identifier",
        "get-task-allow", "keychain-access-groups"}


class Rejected(Exception):
    """Only these bounded, credential-free messages cross the wire."""


def require(condition, reason):
    if not condition:
        raise Rejected(reason)


def run(*args, timeout=100, optional=False, cwd=None):
    try:
        p = subprocess.run(list(map(str, args)), capture_output=True, timeout=timeout,
                           stdin=subprocess.DEVNULL, cwd=cwd)
    except (OSError, subprocess.TimeoutExpired):
        raise Rejected(f"{args[0]} unavailable or timed out") from None
    if p.returncode and not optional:
        raise Rejected(f"{args[0]} {args[1]} exited {p.returncode}. Check Xcode, account and device.")
    return p.stdout if not p.returncode else b""


def extract(ipa, root):
    require(0 < ipa.stat().st_size <= MAX_IPA, "IPA size")
    with zipfile.ZipFile(ipa) as archive:
        require(len(archive.filelist) <= 50000, "ZIP entries")
        seen, total = set(), 0
        for item in archive.infolist():
            name = item.orig_filename
            key = unicodedata.normalize("NFC", name.rstrip("/")).casefold()
            parts = key.split("/")
            require(name == item.filename and "\\" not in name and ":" not in name
                    and len(name.encode("utf-8")) <= 1024
                    and not any(ord(c) < 32 for c in name)
                    and not any(p in ("", ".", "..") for p in parts)
                    and key not in seen and len(parts) < 80, "Unsafe ZIP path")
            seen.add(key)
            mode = item.external_attr >> 16
            require(stat.S_IFMT(mode) in (0, stat.S_IFREG, stat.S_IFDIR)
                    and item.compress_type in (0, 8) and not item.flag_bits & 1, "Unsafe ZIP entry")
            total += item.file_size
            require(total <= MAX_EXPANDED, "ZIP expanded size")
            if not name.startswith("Payload/") or item.is_dir():
                continue
            dest = root / name
            require(dest.resolve().is_relative_to(root.resolve()), "Outside payload")
            dest.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(item) as source, dest.open("xb") as target:
                shutil.copyfileobj(source, target, 256 * 1024)
            dest.chmod(0o700 if mode & 0o111 else 0o600)
    apps = list((root / "Payload").glob("*.app"))
    require(len(apps) == 1 and apps[0].is_dir(), "One Payload app required")
    app = apps[0]
    require(not list(app.rglob("*.app")), "Nested apps unsupported")
    return app


def read_bundle(folder):
    info = folder / "Info.plist"
    require(info.stat().st_size <= 2**20, "Info.plist size")
    data = plistlib.loads(info.read_bytes())
    bid, binary = data["CFBundleIdentifier"], data["CFBundleExecutable"]
    require(BUNDLE.fullmatch(bid) and len(bid) <= 220, "Invalid bundle ID")
    require(isinstance(binary, str) and binary and not any(c in binary for c in "/\\:")
            and Path(binary).name == binary and (folder / binary).is_file(),
            "Invalid executable")
    (folder / binary).chmod(0o700)
    return data


def inspect(app, namespace, *, trusted_self=False):
    result = []
    for path in [app, *sorted(app.rglob("*.appex"))]:
        data = read_bundle(path)
        bid = data["CFBundleIdentifier"]
        if result:
            require(bid.startswith(result[0]["original"] + "."), "Unrelated extension ID")
        rights = run("codesign", "-d", "--entitlements", "-", "--xml", path, optional=True)
        requested = plistlib.loads(rights) if rights else {}
        if bid == namespace + ".lunastore":
            require(trusted_self and path == app, "LunaStore requires a locally approved IPA")
            target = bid
        else:
            target = namespace + ".apps." + bid
        require(len(target) <= 255, "Bundle ID too long")
        result.append(dict(original=bid, target=target,
                           privacy=sorted(k for k in data if "UsageDescription" in k),
                           entitlements=sorted(requested)))
    require(len({x["target"].lower() for x in result}) == len(result) <= 12, "Invalid extensions")
    return result


def identities():
    output = run("security", "find-identity", "-v", "-p", "codesigning").decode()
    return sorted(set(re.findall(r'([A-F0-9]{40}) "Apple Development:', output)))


class Engine:
    def __init__(self, team, device, namespace, capabilities=None, self_ipa=None):
        require(re.fullmatch("[A-Z0-9]{10}", team) and re.fullmatch("[a-fA-F0-9-]{20,50}", device)
                and BUNDLE.fullmatch(namespace), "Invalid team, UDID or namespace")
        self.team, self.device, self.namespace = team, device, namespace
        self.capabilities = capabilities
        self.self_hash = None
        if self_ipa:
            with self_ipa.open("rb") as stream:
                self.self_hash = hashlib.file_digest(stream, "sha256").digest()

    def status(self):
        run("xcrun", "devicectl", "device", "info", "details", "--device", self.device, timeout=30)
        return dict(team=self.team, device=self.device[-6:], namespace=self.namespace,
                    certificates=identities())

    def provision(self, target, root, extra):
        # Build trusted, independent source only. Never pass an IPA project to Xcode.
        seed = Path(__file__).resolve().parent / "Seed.xcodeproj"
        rights = root / "Seed.entitlements"
        rights.write_bytes(plistlib.dumps(extra))
        args = ["xcodebuild", "-project", seed, "-scheme", "Seed",
                "-configuration", "Debug", "-destination", f"platform=iOS,id={self.device}",
                "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
                "-derivedDataPath", root / "Derived", f"DEVELOPMENT_TEAM={self.team}",
                f"PRODUCT_BUNDLE_IDENTIFIER={target}", f"CODE_SIGN_ENTITLEMENTS={rights}", "build"]
        run(*args, timeout=240, cwd=seed.parent)
        built = root / "Derived/Build/Products/Debug-iphoneos/Seed.app"
        profile = built / "embedded.mobileprovision"
        meta = plistlib.loads(run("security", "cms", "-D", "-i", profile))
        ent = plistlib.loads(run("codesign", "-d", "--entitlements", "-", "--xml", built))
        expiry = meta["ExpirationDate"].replace(tzinfo=timezone.utc)
        require(self.team in meta["TeamIdentifier"] and self.device.lower() in
                {udid.lower() for udid in meta["ProvisionedDevices"]}
                and expiry > datetime.now(timezone.utc)
                and ent["application-identifier"].split(".", 1)[1] == target
                and ent["com.apple.developer.team-identifier"] == self.team
                and all(k in ent for k in extra), "Provisioning mismatch")
        valid = set(identities())
        # Select the actual leaf used by Xcode, even with multiple certificates.
        prefix = root / "leaf-"
        run("codesign", "-d", f"--extract-certificates={prefix}", built)
        cert = (root / "leaf-0").read_bytes()
        signer = hashlib.sha1(cert).hexdigest().upper()
        require(signer in valid and cert in meta["DeveloperCertificates"], "Invalid signing identity")
        return profile, ent, signer, expiry.timestamp(), meta["UUID"]

    def prepare(self, ipa, root):
        app = extract(ipa, root)
        trusted = False
        if self.self_hash:
            with ipa.open("rb") as stream:
                trusted = hashlib.file_digest(stream, "sha256").digest() == self.self_hash
        plan = inspect(app, self.namespace, trusted_self=trusted)
        for part in plan:
            extra = {}
            if self.capabilities:
                config = self.capabilities / (part["target"] + ".plist")
                if config.exists():
                    extra = plistlib.loads(config.read_bytes())
            require(not (BASE & set(extra)), "Reserved entitlement")
            part["configured"] = sorted(extra)
            part["extra"] = extra
        return app, plan

    def install(self, app, plan, root, stage):
        stage("provision")
        paths = [app, *sorted(app.rglob("*.appex"))]
        profiles, signers = [], {}
        for i, (path, part) in enumerate(zip(paths, plan, strict=True)):
            sub = root / f"sign-{i}"
            sub.mkdir()
            profile, ent, signer, expiry, uid = self.provision(part["target"], sub, part["extra"])
            profiles.append(dict(id=part["target"], uuid=uid, expiry=expiry, certificate=signer))
            require(signer == profiles[0]["certificate"], "Mixed signing identities")
            info = read_bundle(path)
            info["CFBundleIdentifier"] = part["target"]
            (path / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
            shutil.copyfile(profile, path / "embedded.mobileprovision")
            rights = sub / "actual.plist"
            rights.write_bytes(plistlib.dumps(ent))
            signers[path] = rights
        stage("sign")
        nested = [p for p in app.rglob("*")
                  if (p.is_dir() and p.suffix in (".framework", ".appex"))
                  or (p.is_file() and p.suffix == ".dylib")]
        for path in [*sorted(nested, key=lambda p: -len(p.parts)), app]:
            opts = ["--entitlements", signers[path], "--generate-entitlement-der"] if path in signers else []
            run("codesign", "--force", "--sign", profiles[0]["certificate"], "--timestamp=none", *opts, path)
        run("codesign", "--verify", "--deep", "--strict", app)
        stage("package")
        with zipfile.ZipFile(root / "Signed.ipa", "w", zipfile.ZIP_DEFLATED, compresslevel=2) as out:
            for file in app.rglob("*"):
                if file.is_file():
                    out.write(file, file.relative_to(root))
        stage("install")
        report = root / "result.json"
        run("xcrun", "devicectl", "device", "install", "app", "--device", self.device,
            app, "--json-output", report, timeout=240)
        response = json.loads(report.read_bytes())
        require(response["info"]["outcome"] == "success"
                and any(x.get("bundleID") == plan[0]["target"]
                        for x in response["result"]["installedApplications"]), "Installation unconfirmed")
        return dict(team=self.team, profiles=profiles)
