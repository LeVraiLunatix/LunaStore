"""Single-user HTTPS bridge for an explicitly paired computer. Python 3.11+."""
import argparse
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import ssl
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from engine import Engine, MAX_IPA, Rejected, require, run


class Jobs:
    def __init__(self, engine):
        self.engine = engine
        self.lock = threading.RLock()
        self.current = None
        self.history = {}

    def expire(self):
        with self.lock:
            now = time.monotonic()
            if self.current and self.current["stage"] == "review" and now > self.deadline:
                self.finish("failed", error="Review expired")
            self.history = {k: v for k, v in self.history.items() if now - v[0] < 86400}

    def review(self, stream, size, digest):
        self.expire()
        with self.lock:
            require(not self.current, "Busy")
            require(0 < size <= MAX_IPA and re.fullmatch("[0-9a-f]{64}", digest), "Invalid upload")
            self.current = dict(id=secrets.token_hex(16), stage="upload")
        try:
            self.work = tempfile.TemporaryDirectory(prefix="luna-")
            folder = Path(self.work.name)
            sha = hashlib.sha256()
            ipa = folder / "input.ipa"
            with ipa.open("xb") as dest:
                while size:
                    chunk = stream.read(min(size, 256 * 1024))
                    require(chunk, "Truncated upload")
                    size -= len(chunk)
                    sha.update(chunk)
                    dest.write(chunk)
            require(hmac.compare_digest(sha.hexdigest(), digest), "SHA-256 mismatch")
            self.app, self.plan = self.engine.prepare(ipa, folder)
            public = [{k: v for k, v in part.items() if k != "extra"} for part in self.plan]
            canonical = json.dumps(self.plan, sort_keys=True, default=str).encode()
            binding = hashlib.sha256(canonical + self.engine.team.encode() + self.engine.device.encode()).hexdigest()
            with self.lock:
                self.deadline = time.monotonic() + 600
                self.current.update(stage="review", digest=digest, parts=public, binding=binding,
                                    team=self.engine.team, device=self.engine.device[-6:])
                return self.current.copy()
        except Exception:
            self.finish("failed", error="Review failed")
            raise

    def finish(self, stage, **details):
        with self.lock:
            self.current.update(stage=stage, **details)
            self.history[self.current["id"]] = (time.monotonic(), self.current)
            self.current = None
            if getattr(self, "work", None):
                self.work.cleanup()
                self.work = None

    def process(self):
        def stage(name):
            with self.lock:
                self.current["stage"] = name
        try:
            result = self.engine.install(self.app, self.plan, Path(self.work.name), stage)
            self.finish("done", receipt=result)
        except Exception as exc:
            self.finish("failed", error=str(exc) if isinstance(exc, Rejected) else type(exc).__name__)

    def command(self, job, verb):
        self.expire()
        with self.lock:
            if job in self.history:
                return self.history[job][1]
            require(self.current and self.current["id"] == job, "Unknown job")
            if self.current["stage"] == "review":
                if verb == "DELETE":
                    self.finish("cancelled")
                    return self.history[job][1]
                if verb == "POST":
                    self.current["stage"] = "queued"
                    threading.Thread(target=self.process, daemon=False).start()
            return self.current.copy()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        self.request.settimeout(90)
        super().setup()

    def reply(self, status, value):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def dispatch(self):
        try:
            auth = self.headers.get("Authorization", "")
            if not hmac.compare_digest(auth.encode(), self.server.auth):
                return self.reply(401, {"error": "Unauthorized"})
            jobs = self.server.jobs
            match = re.fullmatch(r"/jobs/([0-9a-f]{32})", self.path)
            if self.command == "GET" and self.path == "/status":
                payload = jobs.engine.status()
            elif self.command == "POST" and self.path == "/review":
                require(not self.headers.get("Transfer-Encoding"), "Length required")
                payload = jobs.review(self.rfile, int(self.headers.get("Content-Length", 0)),
                                      self.headers.get("X-SHA256", ""))
            elif match:
                payload = jobs.command(match[1], self.command)
            else:
                return self.reply(404, {"error": "Unknown route"})
        except Rejected as exc:
            return self.reply(409 if str(exc) == "Busy" else 422, {"error": str(exc)})
        except Exception as exc:
            return self.reply(400, {"error": type(exc).__name__})
        self.reply(200, payload)

    do_GET = do_POST = do_DELETE = dispatch


class Server(ThreadingHTTPServer):
    def get_request(self):
        conn, peer = super().get_request()
        conn.settimeout(8)
        return self.context.wrap_socket(conn, server_side=True), peer

    def service_actions(self):
        self.jobs.expire()


def serve(address, engine, cert, key, token, *, password=None):
    server = Server(address, Handler)
    server.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.context.minimum_version = ssl.TLSVersion.TLSv1_2
    server.context.load_cert_chain(cert, key, password=password)
    server.auth = ("Bearer " + token).encode()
    server.jobs = Jobs(engine)
    return server


def main():
    parser = argparse.ArgumentParser()
    for arg in ("team", "device", "namespace", "host"):
        parser.add_argument("--" + arg, required=True)
    parser.add_argument("--port", type=int, default=8743)
    parser.add_argument("--capabilities", type=Path)
    parser.add_argument("--self-ipa", type=Path)
    args = parser.parse_args()
    require(re.fullmatch(r"[a-zA-Z0-9-]+\.local", args.host), "Use MacName.local")
    engine = Engine(args.team, args.device, args.namespace, args.capabilities, args.self_ipa)
    os.umask(0o077)
    engine.status()
    home = Path.home() / ".lunastore" / args.host
    home.mkdir(parents=True, exist_ok=True)
    cert, key = home / "server.pem", home / "server.key"
    if not cert.exists():
        cfg = home / "openssl.cnf"
        cfg.write_text(f"""[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN={args.host}
[ext]
subjectAltName=DNS:{args.host}
basicConstraints=critical,CA:FALSE
extendedKeyUsage=serverAuth
keyUsage=critical,digitalSignature,keyEncipherment
""")
        run("openssl", "req", "-newkey", "rsa:3072", "-x509", "-nodes", "-sha256",
            "-days", "180", "-config", cfg, "-keyout", key, "-out", cert)
    secret = home / f"{args.team}-{args.device}-{args.namespace}.token"
    if not secret.exists():
        secret.write_text(secrets.token_hex(32))
    token = secret.read_text().strip()
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
    with serve((args.host, args.port), engine, cert, key, token) as server:
        print("Private pairing code. Paste only into your own iPhone.")
        print(f"https://{args.host}:{args.port}|{fingerprint}|{token}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
