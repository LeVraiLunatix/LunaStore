"""Windows desktop UI. The signed-device workflow starts only after explicit user actions."""
from datetime import datetime
import hashlib
import json
from pathlib import Path
import queue
import ssl
import sys
import tempfile
import threading
import time
import tkinter as tk
from tkinter import messagebox, simpledialog, ttk
import qrcode

from windows_engine import (IPA, SELF, BASE, Worker, WindowsEngine, Rejected, CertificateError, addresses, bridge,
                            identity, read_bundle, require)

BG, PANEL, TEXT, MUTED, ACCENT = "#111019", "#201e2b", "#faf9ff", "#c5bfd7", "#ad98ff"
STAGES = dict(provision="Création des profils auprès d’Apple…", sign="Signature sur ce PC…",
              install="Installation et vérification sur l’iPhone…")


def certificate_report(info):
    rows = info["entries"]
    usable = any(row.get("active") and row.get("matching") for row in rows)
    if usable:
        message = "LunaStore a trouvé une clé compatible sur ce PC. Réessaie l’installation avec cette équipe."
    elif any(row.get("unreadable") for row in rows):
        message = "Certaines données sont illisibles. Reconnecte-toi puis vérifie à nouveau."
    elif rows:
        message = "Aucun certificat utilisable avec la clé de ce PC. Un certificat créé dans Sideloadly peut dépendre de sa propre clé."
    else:
        message = "Apple ne renvoie aucun certificat de développement iOS pour cette équipe."
    lines = []
    for row in rows:
        if row.get("unreadable"):
            lines.append("• Certificat illisible")
            continue
        expiry = datetime.fromtimestamp(row["expiry"]).strftime("%d/%m/%Y")
        status = "hors validité" if not row["active"] else "clé compatible" if row["matching"] else "autre clé"
        lines.append(f"• {row['machine'] or 'Nom non fourni'}  ·  {expiry}  ·  {status}")
    advice = ("Le nombre de certificats seul ne confirme pas une limite. Si Apple renvoie 7460, "
              "choisis une autre équipe autorisée ou un autre compte Apple personnel pour conserver les apps Sideloadly. "
              "Garde la même équipe sur l’iPhone. Aucun certificat n’est révoqué ici.")
    local = "Clé LunaStore présente" if info["local"] else "Aucune clé LunaStore enregistrée sur ce PC pour ce compte"
    return "\n\n".join(filter(None, [message, local, "\n".join(lines), advice]))


def qr_matrix(code):
    qr = qrcode.QRCode(border=4)
    qr.add_data("LUNA1|" + code)
    qr.make(fit=True)
    return qr.get_matrix()


class Desktop:
    def __init__(self, root, worker):
        self.root, self.worker = root, worker
        self.events = queue.Queue()
        self.server = self.window = None
        self.devices, self.teams = [], []
        self.busy = False
        root.configure(bg=BG)
        icon = BASE / ("Luna.png" if hasattr(sys, "_MEIPASS") else "../Resources/Assets.xcassets/AppIcon.appiconset/Luna.png")
        self.icon = tk.PhotoImage(file=str(icon)).subsample(32)
        root.iconphoto(True, self.icon)
        root.title("LunaStore  •  Compagnon Windows 1.1")
        root.resizable(False, False)
        root.protocol("WM_DELETE_WINDOW", self.close)
        body = tk.Frame(root, bg=BG, padx=27, pady=20)
        body.pack()
        self.label(body, "☾   LunaStore", 23, TEXT, "bold")
        self.label(body, "COMPAGNON WINDOWS     /     iOS 26", 9, ACCENT, "bold")
        p = self.panel(body, "1     Connecte ton iPhone")
        self.label(p, "Ouvre Appareils Apple, branche l’iPhone en USB,\ndéverrouille-le et accepte « Faire confiance ».")
        line = self.row(p)
        self.phone = self.combo(line, 27)
        self.refresh = self.button(line, "Détecter", self.detect)
        p = self.panel(body, "2     Jumelle LunaStore par USB")
        self.label(p, "Si LunaStore est installé, affiche son code USB.\nConnecte ton compte Apple dans l’app sur l’iPhone.")
        self.prepare = self.button(p, "Jumeler par USB", self.prepare_phone, True)
        p = self.panel(body, "Option · Installation depuis le PC")
        line = self.row(p)
        self.team = self.combo(line, 15)
        self.login = self.button(line, "Connexion", self.connect)
        self.certificates = self.button(line, "Certificats", self.inspect_certificates)
        self.install = self.button(p, "Installer ou renouveler LunaStore", self.bootstrap, True)
        self.label(p, "Facultatif · mode ordinateur avec QR et câble USB")
        line = self.row(p)
        self.host = self.combo(line, 19)
        self.host.bind("<<ComboboxSelected>>", lambda _: self.buttons())
        self.start = self.button(line, "Afficher le QR code", self.pair)
        self.stop = self.button(p, "Arrêter le partage", self.disconnect)
        self.message = tk.StringVar(value="Recherche des appareils USB…")
        tk.Label(body, textvariable=self.message, justify="left", anchor="w", width=51,
                 wraplength=370, font=("Segoe UI", 10), bg=BG, fg=ACCENT).pack(fill="x", pady=(8, 0))
        self.buttons()
        self.tick()

    def label(self, parent, text, size=10, color=MUTED, weight="normal"):
        tk.Label(parent, text=text, justify="left", font=("Segoe UI", size, weight),
                 fg=color, bg=parent["bg"]).pack(anchor="w")

    def row(self, parent):
        frame = tk.Frame(parent, bg=PANEL)
        frame.pack(fill="x", pady=(7, 0))
        return frame

    def panel(self, parent, title):
        frame = tk.Frame(parent, bg=PANEL, padx=15, pady=10)
        frame.pack(fill="x", pady=(11, 0))
        self.label(frame, title, 12, TEXT, "bold")
        return frame

    def button(self, parent, label, action, primary=False):
        b = tk.Button(parent, text=label, command=action, bg=ACCENT if primary else "#39334f",
                      fg=BG if primary else TEXT, disabledforeground="#42336c" if primary else "#b1a9c5", activebackground="#d1c5ff",
                      font=("Segoe UI", 10, "bold"), bd=0, padx=13, pady=6, cursor="hand2")
        if primary or label.startswith("Arrêter"):
            b.pack(fill="x", pady=(8, 0))
        else:
            b.pack(side="right", padx=(10, 0))
        return b

    def combo(self, parent, width):
        box = ttk.Combobox(parent, width=width, state="readonly", font=("Segoe UI", 10))
        box.pack(side="left", fill="x", expand=True)
        return box

    def buttons(self):
        editable = not self.busy and not self.server
        for box in (self.phone, self.host, self.team):
            box.config(state="readonly" if editable else "disabled")
        for button, enabled in ((self.refresh, editable), (self.login, editable and self.devices),
                                (self.certificates, not self.busy and self.teams),
                                (self.install, not self.busy and self.teams and self.devices),
                                (self.prepare, editable and self.devices),
                                (self.start, not self.busy and self.teams and self.devices and self.host.current() >= 0),
                                (self.stop, self.server and not self.busy)):
            button.config(state="normal" if enabled else "disabled")

    def tick(self):
        while not self.events.empty():
            fn = self.events.get_nowait()
            fn()
        self.root.after(70, self.tick)

    def run(self, msg, work, done, failed=None):
        self.busy = True
        self.message.set(msg)
        self.buttons()

        def complete(result=None, error=None, certificate=False):
            self.busy = False
            if error:
                if failed:
                    failed()
                self.message.set(error)
                if certificate:
                    messagebox.showerror("Certificat de développement", error, parent=self.root)
            else:
                done(result)
            self.buttons()

        def job():
            try:
                result = work()
                self.events.put(lambda: complete(result))
            except Exception as exc:
                certificate = isinstance(exc, CertificateError)
                error = str(exc) if isinstance(exc, Rejected) else "Échec de l’opération (" + type(exc).__name__ + "). Vérifie la connexion et relance le compagnon."
                self.events.put(lambda: complete(error=error, certificate=certificate))
        threading.Thread(target=job, daemon=True).start()

    def detect(self):
        try:
            hosts = addresses()
        except OSError:
            hosts = []
        self.host.config(values=hosts)
        self.host.set(hosts[0] if len(hosts) == 1 else "Choisir l’adresse" if hosts else "Réseau absent")
        self.devices = []
        self.phone.set("")
        self.phone.config(values=())

        def found(devices):
            self.devices = devices
            values = ["USB  •  …" + d[-6:] for d in devices]
            self.phone.config(values=values)
            if not devices:
                self.phone.set("Aucun iPhone en USB")
            if not self.teams:
                self.team.set("Déconnecté")
            if devices:
                self.phone.current(0)
            self.message.set("Sélectionne ton iPhone puis clique sur Jumeler par USB." if devices and not self.teams
                             else "Appareil détecté." if devices else "Aucun iPhone détecté. Vérifie le câble et clique sur Détecter.")
        self.run("Recherche des appareils USB…", lambda: self.worker.call("devices"), found)

    def prompt(self, request):
        result = queue.Queue()

        def ask():
            answer = {}
            try:
                if request["prompt"] == "method":
                    if messagebox.askyesno("Vérification Apple", "Envoyer le code sur tes appareils de confiance ?"):
                        answer = {"method": "devices"}
                    else:
                        for number in request.get("numbers", []):
                            if messagebox.askyesno("SMS", "Envoyer le code au numéro finissant par " + str(number["suffix"]) + " ?"):
                                answer = {"sms": number["id"]}
                                break
                else:
                    code = simpledialog.askstring("Vérification Apple", ("Code refusé. " if request["failed"] else "")
                                                  + "Saisis le code Apple à six chiffres.", show="•", parent=self.root)
                    if code:
                        answer = {"code": code.strip()}
            finally:
                result.put(answer)
        self.events.put(ask)
        return result.get()

    def connect(self):
        device = self.devices[self.phone.current()]

        def sign_in(_):
            wait = int(getattr(self, "login_block", 0) - time.time())
            if wait > 0:
                # Hammering Apple after a refusal is what keeps accounts locked.
                self.message.set(f"Pause de sécurité : attends encore {wait // 60 + 1} min avant de te reconnecter à Apple.")
                return
            if not messagebox.askokcancel("Connexion Apple",
                    "LunaStore utilise une bibliothèque indépendante, isideload. "
                    "Le service tiers mac-ani.jkcoxson.com reçoit les données techniques Anisette nécessaires à la connexion. "
                    "Le mot de passe sert à l’authentification Apple et n’est pas enregistré par le compagnon.\n\n"
                    "Les clés de développement et les données Anisette persistent dans le Gestionnaire d’identifiants Windows. Continuer ?"):
                self.message.set("Connexion annulée.")
                return
            email = simpledialog.askstring("Compte Apple", "Adresse du compte Apple", parent=self.root)
            if not email:
                return
            password = simpledialog.askstring("Compte Apple", "Mot de passe Apple", show="•", parent=self.root)
            if not password:
                return
            self.teams = []
            self.team.set("")
            self.team.config(values=())
            self.run("Connexion à Apple…", lambda: self.worker.call("login", email=email.strip(), password=password,
                                                                    consent=True, prompt=self.prompt), authorized,
                     lambda: setattr(self, "login_block", time.time() + 300))

        def authorized(teams):
            self.teams = teams
            self.team.config(values=[t["team"] + "  " + (t["name"] or "") for t in teams])
            self.team.current(0)
            self.message.set("Vérifie l’équipe sélectionnée avant l’installation.")
        self.run("Vérification du jumelage USB…", lambda: self.worker.call("probe", device=device), sign_in)

    def inspect_certificates(self):
        team = self.teams[self.team.current()]["team"]
        def show(info):
            self.message.set("Diagnostic terminé. Aucun certificat créé ou révoqué.")
            messagebox.showinfo("Certificats · " + team, certificate_report(info), parent=self.root)
        self.run("Lecture des certificats de l’équipe auprès d’Apple…",
                 lambda: self.worker.call("certificates", team=team), show)

    def engine(self):
        return WindowsEngine(self.teams[self.team.current()]["team"], self.devices[self.phone.current()], self.worker)

    def bootstrap(self):
        engine = self.engine()
        if not messagebox.askokcancel("Installer LunaStore",
                f"iPhone …{engine.device[-6:]}   •   Équipe {engine.team}\n\nEnregistrer si nécessaire cet appareil, "
                "un certificat et un identifiant auprès d’Apple, puis signer et installer l’IPA intégrée ? "
                "Cette action peut mettre à jour une installation existante et utiliser ton quota Apple."):
            return

        def stage(name):
            self.events.put(lambda: self.message.set(STAGES[name]))

        def installed(receipt):
            date = datetime.fromtimestamp(receipt["profiles"][0]["expiry"]).strftime("%d/%m/%Y à %H:%M")
            self.message.set("Installation vérifiée sur l’iPhone. Profil valable jusqu’au " + date + ".")
            messagebox.showinfo("LunaStore installé", "Ouvre LunaStore. Si iOS le demande, active le mode développeur et approuve le profil dans Réglages.")
        self.run("Préparation de l’IPA intégrée…", lambda: engine.bootstrap(stage), installed)

    def prepare_phone(self):
        device = self.devices[self.phone.current()]
        code = simpledialog.askstring("Jumeler par USB", f"Sur l’iPhone …{device[-6:]}, ouvre LunaStore puis Générer un code USB.\n"
                "Saisis les 8 chiffres pour autoriser le transfert de la clé de jumelage dans cette app uniquement. "
                "Ce code ne vient pas d’Apple.", parent=self.root)
        if code is None:
            return
        code = code.replace(" ", "")
        if not (len(code) == 8 and code.isascii() and code.isdigit()):
            self.message.set("Le code USB LunaStore doit contenir 8 chiffres.")
            return
        def finish(_):
            self.message.set("Clé transférée. Active le Wi-Fi et LocalDevVPN puis touche Vérifier le jumelage USB dans LunaStore.")
        self.run("Jumelage sécurisé par USB…", lambda: self.worker.call("prepare-phone", device=device,
                 code=code, consent=True), finish)

    def pair(self):
        if self.server:
            self.show_code()
            return
        engine, host = self.engine(), self.host.get()
        if not messagebox.askokcancel("Réseau privé",
                f"Autoriser les demandes de signature depuis l’iPhone jumelé sur {host}, port 8743 ? "
                "Utilise un réseau de confiance et ne partage pas le QR code."):
            return

        def open_bridge():
            engine.status()
            return bridge(engine, host)

        def started(pair):
            self.server, self.code = pair
            threading.Thread(target=self.server.serve_forever, daemon=True).start()
            self.message.set("Partage actif. Laisse cette fenêtre ouverte pour les installations depuis l’iPhone.")
            self.show_code()
        self.run("Vérification de la session et démarrage du serveur…", open_bridge, started)

    def show_code(self):
        if self.window and self.window.winfo_exists():
            self.window.lift()
            return
        self.window = w = tk.Toplevel(self.root, bg=PANEL, padx=18, pady=15)
        w.title("Jumelage privé")
        self.label(w, "Scanner dans LunaStore", 15, TEXT, "bold")
        self.label(w, "Réglages › Compte Apple et ordinateur\nScanne ce code puis vérifie la connexion.")
        grid = qr_matrix(self.code)
        size = len(grid) * 5
        canvas = tk.Canvas(w, width=size, height=size, bg="white", highlightthickness=0)
        canvas.pack(pady=12)
        for y, row in enumerate(grid):
            for x, black in enumerate(row):
                if black:
                    canvas.create_rectangle(5*x, 5*y, 5*x+5, 5*y+5, fill="black", outline="")
        entry = ttk.Entry(w, width=38, show="•")
        entry.insert(0, self.code)
        entry.config(state="readonly")
        entry.pack(fill="x")
        self.button(w, "Afficher ou masquer le code", lambda: entry.config(show="" if entry.cget("show") else "•"), True)
        self.button(w, "Révoquer ce jumelage", self.revoke, True)

    def revoke(self):
        if messagebox.askokcancel("Révoquer", "Invalider ce QR code et arrêter le partage ?", parent=self.window):
            engine, host = self.engine(), self.host.get()
            if self.disconnect():
                try:
                    replacement, _ = bridge(engine, host, reset=True)
                    replacement.server_close()
                    self.message.set("Code révoqué. Affiche un nouveau QR code pour jumeler à nouveau.")
                except Exception:
                    self.message.set("Impossible de confirmer la révocation. Laisse le partage arrêté.")

    def disconnect(self):
        if self.server:
            if self.server.jobs.current:
                messagebox.showinfo("Opération en cours", "Termine ou annule la demande sur l’iPhone.")
                return False
            self.server.shutdown()
            self.server.server_close()
            self.server = self.code = None
            if self.window and self.window.winfo_exists():
                self.window.destroy()
            self.message.set("Partage arrêté. Ferme la fenêtre pour terminer la session Apple.")
            self.buttons()
        return True

    def close(self):
        if self.busy and not messagebox.askyesno("Quitter", "Une opération est en cours. L’interrompre et quitter ?"):
            return
        if self.disconnect():
            self.root.destroy()


def diagnostic(worker):
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        e = WindowsEngine("ABCDEFGHIJ", "0"*24, worker)
        app, plan = e.prepare(IPA, root)
        e.rewrite(app, plan)
        info = read_bundle(app)
        require(info["CFBundleIdentifier"] == "ls.abcdefghij." + SELF, "ID")
        require(info["CFBundleIdentifier"] + ".refresh" in info["BGTaskSchedulerPermittedIdentifiers"], "BG")
        first = identity("192.168.0.2", root / "temp")
        require(first == identity("192.168.0.2", root / "temp"), "DPAPI")
        pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(first["cert"])).hexdigest()
        require(qr_matrix("https://192.168.0.2:8743|" + pin + "|" + first["token"]), "QR")
        try:
            count = len(worker.call("devices"))
        except Rejected:
            count = "driver unavailable"
        return dict(ipa=hashlib.sha256(IPA.read_bytes()).hexdigest(), usb=count, dpapi=True, qr=True)


if __name__ == "__main__":
    root = tk.Tk()
    root.withdraw()
    worker = Worker()
    try:
        app = Desktop(root, worker)
        if len(sys.argv) == 3 and sys.argv[1] == "--self-test":
            report = Path(sys.argv[2])
            try:
                root.update_idletasks()
                result = diagnostic(worker)
            except Exception as exc:
                result = dict(error=type(exc).__name__)
            report.write_text(json.dumps(result), encoding="utf-8")
            root.destroy()
        else:
            root.deiconify()
            app.detect()
            root.mainloop()
    finally:
        worker.close()
