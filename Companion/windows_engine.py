"""Windows implementation of the LunaStore protocol. No network login in this process."""
import hashlib
import ipaddress
import json
import os
from pathlib import Path, PureWindowsPath
import plistlib
import struct
import secrets
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import zipfile
from datetime import datetime, timezone, timedelta

import win32crypt
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization as ser
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID, ExtendedKeyUsageOID

from engine import Engine, Rejected, extract, read_bundle, require
from server import serve

BASE = Path(getattr(sys, "_MEIPASS", Path(__file__).parent))
WORKER = BASE / ("luna-worker.exe" if hasattr(sys, "_MEIPASS") else "windows/target/release/luna-worker.exe")
IPA = BASE / ("LunaStore.ipa" if hasattr(sys, "_MEIPASS") else "../build/LunaStore.ipa")
SELF = "app.lunastore.lunastore"

ERRORS = {
    "container": "Accès à LunaStore refusé. Ouvre l’app sur l’iPhone déverrouillé avec le mode développeur activé.",
    "not_installed": "LunaStore introuvable. Installe l’IPA sur l’iPhone en conservant LunaStore dans l’identifiant.",
    "pair_code": "Code USB invalide ou expiré. Génère un nouveau code dans LunaStore et saisis-le dans les cinq minutes.",
    "remote": "Jumelage USB indisponible. Déverrouille l’iPhone et vérifie la confiance et le mode développeur.",
    "driver": "Ouvre Appareils Apple sous Windows, vérifie le pilote USB puis réessaie.",
    "usb": "Branche et déverrouille l’iPhone avec un câble USB de données.",
    "trust": "Déverrouille l’iPhone, ouvre Appareils Apple et accepte « Faire confiance ».",
    "device": "L’iPhone connecté a changé.",
    "auth": "Connexion Apple interrompue. Vérifie le réseau, le compte et la double authentification.",
    "anisette": "Le service Anisette est indisponible.",
    "locked": "Apple a verrouillé ce compte. Arrête d’essayer : chaque tentative prolonge le blocage. Déverrouille-le sur iforgot.apple.com, attends quelques minutes puis reconnecte-toi une seule fois.",
    "rate": "Apple limite les tentatives de connexion. Attends au moins 30 minutes avant de réessayer.",
    "password": "Apple refuse l’identifiant ou le mot de passe. Vérifie-les sur appleid.apple.com avant de réessayer, sans insister.",
    "teams": "Équipe indisponible. Vérifie ton compte et les accords sur developer.apple.com.",
    "session": "Session Apple indisponible. Relance le compagnon et reconnecte-toi.",
    "register": "Apple n’a pas enregistré cet iPhone. Vérifie les droits et quotas de l’équipe.",
    "cert_quota": "Apple 7460 · Limite de certificats atteinte pour cette équipe. Ouvre Certificats. Aucun certificat révoqué.",
    "cert_list": "Impossible de lire les certificats chez Apple. Vérifie la connexion et reconnecte-toi. Aucune limite confirmée.",
    "cert_read": "Windows ne peut pas lire la clé de LunaStore. Vérifie le Gestionnaire d’identifiants et ta session Windows.",
    "cert_save": "Windows n’a pas confirmé la sauvegarde de la clé. Aucun certificat demandé. Vérifie le Gestionnaire d’identifiants.",
    "cert_key": "Clé de signature LunaStore illisible. Elle a été conservée. Vérifie le compte et la session Windows.",
    "cert_generate": "Impossible de générer la clé de signature sur ce PC.",
    "cert_format": "Le format d’un certificat renvoyé par Apple est illisible. Ouvre Certificats.",
    "cert_chain": "Chaîne de certification Apple non vérifiable. Vérifie le profil et l’heure du PC.",
    "cert_csr": "Impossible de préparer la demande de certificat sur ce PC.",
    "cert_request": "Apple n’a pas confirmé la demande de certificat. Vérifie tes accords sur developer.apple.com et l’équipe choisie.",
    "cert_pending": "Certificat demandé mais pas encore visible. Attends quelques minutes et clique sur Certificats avant de réessayer.",
    "appids": "Création des identifiants refusée. Vérifie le quota de l’équipe.",
    "provision": "Impossible d’obtenir le profil auprès d’Apple.",
    "profile": "Profil invalide pour cet iPhone, cette app ou ce certificat.",
    "bundle": "Structure de l’application incompatible.",
    "sign": "La signature du binaire iOS a échoué.",
    "install": "Installation USB non confirmée. Vérifie le mode développeur, la place et les quotas.",
    "lookup": "Impossible de confirmer la version installée. Vérifie l’iPhone.",
    "timeout": "Délai dépassé. Vérifie la connexion et l’état de l’iPhone.",
}


class CertificateError(Rejected):
    def __init__(self, code, number=None):
        self.code = code
        prefix = f"Apple {number} · " if type(number) is int else ""
        super().__init__(prefix + ERRORS[code] + f" [{code}]")


class Worker:
    def __init__(self):
        self.lock = threading.Lock()
        self.process = subprocess.Popen([str(WORKER)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, encoding="utf-8",
                                        creationflags=subprocess.CREATE_NO_WINDOW)

    def close(self):
        if self.process.poll() is None:
            self.process.terminate()
        self.process.wait(timeout=5)
        self.process.stdin.close()
        self.process.stdout.close()

    def call(self, op, *, prompt=None, stage=None, **args):
        with self.lock:
            def send(obj):
                self.process.stdin.write(json.dumps(obj) + "\n")
                self.process.stdin.flush()
            send(dict(op=op, **args))
            args.clear()
            number = None
            while True:
                line = self.process.stdout.readline(65536)
                require(line, "Moteur Windows arrêté. Relance le compagnon.")
                value = json.loads(line)
                if "apple_code" in value:
                    number = value["apple_code"]
                elif "prompt" in value:
                    send(prompt(value) if prompt else {})
                elif "stage" in value:
                    if stage:
                        stage(value["stage"])
                elif "ok" in value:
                    return value["ok"]
                elif value.get("error", "").startswith("cert_") and value["error"] in ERRORS:
                    raise CertificateError(value["error"], number)
                else:
                    raise Rejected(ERRORS.get(value.get("error"), "Opération refusée."))


def safe_name(name):
    return (isinstance(name, str) and name and not name.endswith((" ", "."))
            and not any(c in '<>:"/\\|?*' or ord(c) < 32 for c in name)
            and not PureWindowsPath(name).is_reserved())


def validate_bundle(folder):
    data = read_bundle(folder)
    require(safe_name(data["CFBundleExecutable"]), "Invalid executable")
    require(not (folder / "SC_Info").exists(), "Encrypted apps unsupported")
    for section in ("PlugIns", "Frameworks"):
        base = folder / section
        if base.exists():
            for child in base.iterdir():
                if child.is_dir() and (child / "Info.plist").exists():
                    require(child.suffix == (".appex" if section == "PlugIns" else ".framework"),
                            "Unexpected nested bundle")
                    validate_bundle(child)
    return data


def original_rights(executable):
    """Read the XML entitlement names in the ARM64 code signature, never import their values."""
    size = executable.stat().st_size
    with executable.open("rb") as stream:
        def read(at, count):
            require(0 <= at <= size - count, "Truncated Mach-O")
            stream.seek(at)
            return stream.read(count)

        base, length = 0, size
        magic, count = struct.unpack(">II", read(0, 8))
        if magic in (0xCAFEBABE, 0xCAFEBABF):
            require(0 < count <= 32, "Invalid architectures")
            wide = magic == 0xCAFEBABF
            width = 32 if wide else 20
            for i in range(count):
                arch = read(8 + i * width, width)
                if struct.unpack_from(">I", arch)[0] == 0x0100000C:
                    base, length = struct.unpack_from(">QQ" if wide else ">II", arch, 8)
                    break
        magic, cpu, _, kind, commands, total, _, _ = struct.unpack("<8I", read(base, 32))
        require(magic == 0xFEEDFACF and cpu == 0x0100000C and kind == 2, "ARM64 executable required")
        require(base + length <= size and commands <= 4096 and 32 + total <= length, "Invalid Mach-O")
        cursor, signature = base + 32, None
        for _ in range(commands):
            cmd, n = struct.unpack("<II", read(cursor, 8))
            require(n >= 8 and cursor + n <= base + 32 + total, "Invalid load command")
            if cmd in (0x21, 0x2C):
                require(n >= 20 and read(cursor + 16, 4) == bytes(4), "Encrypted IPA unsupported")
            if cmd == 0x1D:
                require(n >= 16 and signature is None, "Invalid code signature command")
                signature = struct.unpack("<II", read(cursor + 8, 8))
            cursor += n
        if signature is None:
            return []
        at, capacity = signature
        require(at + capacity <= length and capacity >= 12, "Invalid signature size")
        magic, used, count = struct.unpack(">III", read(base + at, 12))
        require(magic == 0xFADE0CC0 and count <= 128 and 12 + count*8 <= used <= capacity, "Invalid signature")
        has_der = False
        for i in range(count):
            slot, offset = struct.unpack(">II", read(base + at + 12 + i*8, 8))
            has_der |= slot == 7
            if slot == 5:
                require(offset + 8 <= used, "Invalid entitlements")
                magic, n = struct.unpack(">II", read(base + at + offset, 8))
                require(magic == 0xFADE7171 and 8 <= n <= 1048576 and offset + n <= used, "Invalid XML rights")
                rights = plistlib.loads(read(base + at + offset + 8, n-8).rstrip(b"\0"))
                require(isinstance(rights, dict) and len(rights) <= 512, "Invalid entitlements")
                return sorted(rights)
        return ["Droits DER non lisibles"] if has_der else []


class WindowsEngine(Engine):
    def __init__(self, team, device, worker, ipa=IPA):
        super().__init__(team, device, "ls." + team.lower(), self_ipa=ipa)
        self.worker, self.ipa = worker, ipa

    def status(self):
        certs = self.worker.call("status", device=self.device, team=self.team)
        return dict(team=self.team, device=self.device[-6:], namespace=self.namespace, certificates=certs)

    def prepare(self, ipa, root):
        with zipfile.ZipFile(ipa) as archive:
            require(len(archive.filelist) <= 50000, "ZIP entries")
            for item in archive.infolist():
                require(all(safe_name(p) for p in item.orig_filename.rstrip("/").split("/")), "Windows path")
        app = extract(ipa, root)
        data = validate_bundle(app)
        original = data["CFBundleIdentifier"]
        if original.lower() == SELF:
            with ipa.open("rb") as stream:
                require(hashlib.file_digest(stream, "sha256").digest() == self.self_hash, "Unknown LunaStore IPA")
        plan = []
        for bundle in [app, *sorted(app.rglob("*.appex"))]:
            if bundle != app:
                require(bundle.parent == app / "PlugIns" and bundle.suffix == ".appex", "Nested extension")
            info = read_bundle(bundle)
            bid = info["CFBundleIdentifier"]
            require(bundle == app or bid.startswith(original + "."), "Unrelated extension")
            require(isinstance(info.get("CFBundleVersion"), str), "Missing build")
            plan.append(dict(original=bid, target=self.namespace + "." + bid,
                             privacy=sorted(k for k in info if "UsageDescription" in k),
                             entitlements=original_rights(bundle / info["CFBundleExecutable"]),
                             configured=[], extra=str(bundle.relative_to(app))))
        require(len({x["target"].lower() for x in plan}) == len(plan) <= 12, "Invalid extensions")
        return app, plan

    def rewrite(self, app, plan):
        for part in plan:
            folder = app / part["extra"]
            info = read_bundle(folder)
            require(info["CFBundleIdentifier"] == part["original"], "Bundle changed")
            info["CFBundleIdentifier"] = part["target"]
            key = "BGTaskSchedulerPermittedIdentifiers"
            if key in info:
                info[key] = [v.replace(part["original"], part["target"], 1)
                             if v.startswith(part["original"] + ".") else v for v in info[key]]
            (folder / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        if plan[0]["original"] == SELF:
            import shutil
            shutil.copyfile(self.ipa, app / "LunaSeed.ipa")

    def install(self, app, plan, root, stage):
        self.rewrite(app, plan)
        return self.worker.call("install", device=self.device, team=self.team, path=str(app.resolve()),
                                targets=[x["target"] for x in plan], stage=stage)

    def bootstrap(self, stage):
        with tempfile.TemporaryDirectory(prefix="luna-") as work:
            app, plan = self.prepare(self.ipa, Path(work))
            require(plan[0]["original"] == SELF, "LunaStore IPA required")
            return self.install(app, plan, Path(work), stage)


def private(host):
    return any(ipaddress.ip_address(host) in ipaddress.ip_network(cidr)
               for cidr in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))


def addresses():
    return sorted({a[4][0] for a in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)
                   if private(a[4][0])})


def identity(host, path, reset=False):
    now = datetime.now(timezone.utc)
    if path.exists() and not reset:
        data = json.loads(win32crypt.CryptUnprotectData(path.read_bytes(), None, None, None, 1)[1])
        cert = x509.load_pem_x509_certificate(data["cert"].encode())
        if cert.not_valid_after_utc > now + timedelta(hours=12):
            return data
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, host)])
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(minutes=5))
            .not_valid_after(now + timedelta(days=180))
            .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address(host))]), False)
            .add_extension(x509.BasicConstraints(ca=False, path_length=None), True)
            .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), False)
            .add_extension(x509.KeyUsage(True, False, True, False, False, False, False, None, None), True)
            .sign(key, hashes.SHA256()))
    data = dict(cert=cert.public_bytes(ser.Encoding.PEM).decode(), token=secrets.token_hex(32),
                key=key.private_bytes(ser.Encoding.PEM, ser.PrivateFormat.PKCS8, ser.NoEncryption()).decode())
    encrypted = win32crypt.CryptProtectData(json.dumps(data).encode(), "LunaStore", None, None, None, 1)
    path.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        temp.write(encrypted)
    os.replace(temp.name, path)
    return data


def bridge(engine, host, reset=False, *, storage=None, port=8743):
    require(private(host), "Sélectionne une adresse IPv4 privée.")
    base = storage or Path(os.environ["LOCALAPPDATA"]) / "LunaStore"
    tag = hashlib.sha256(f"{engine.team}|{engine.device}|{host}".encode()).hexdigest()
    data = identity(host, base / (tag + ".dpapi"), reset)
    with tempfile.TemporaryDirectory() as work:
        cert, key = Path(work) / "tls.crt", Path(work) / "tls.key"
        cert.write_bytes(data["cert"].encode())
        password = secrets.token_bytes(32).hex().encode()
        private_key = ser.load_pem_private_key(data["key"].encode(), password=None)
        key.write_bytes(private_key.private_bytes(ser.Encoding.PEM, ser.PrivateFormat.PKCS8,
                                                  ser.BestAvailableEncryption(password)))
        server = serve((host, port), engine, cert, key, data["token"], password=password)
    pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(data["cert"])).hexdigest()
    return server, f"https://{host}:{server.server_port}|{pin}|" + data["token"]
