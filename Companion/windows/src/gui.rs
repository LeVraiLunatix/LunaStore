//! The companion window. All Apple and iPhone work happens in a `--worker` child process.
use crate::ipa;
use eframe::egui::{self, Color32, RichText};
use serde_json::{Value, json};
use std::{
    collections::VecDeque,
    io::{BufRead, BufReader, Write},
    os::windows::process::CommandExt,
    path::PathBuf,
    process::{Child, ChildStdin, Command, Stdio},
    sync::mpsc,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use zeroize::Zeroizing;

const ACCENT: Color32 = Color32::from_rgb(124, 92, 255);
const CREATE_NO_WINDOW: u32 = 0x0800_0000;
/// Hammering Apple after a refusal is what gets accounts locked.
const LOGIN_PAUSE: u64 = 300;

#[derive(Clone, Copy, PartialEq)]
enum Job {
    Phones,
    Resume,
    Login,
    Install,
    Pair,
    Logout,
}

struct Worker {
    child: Child,
    stdin: ChildStdin,
    lines: mpsc::Receiver<Value>,
}

impl Worker {
    fn start(ctx: &egui::Context) -> std::io::Result<Self> {
        let mut child = Command::new(std::env::current_exe()?)
            .arg("--worker")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()?;
        let stdin = child.stdin.take().expect("piped");
        let stdout = child.stdout.take().expect("piped");
        let (tx, lines) = mpsc::channel();
        let ctx = ctx.clone();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                if let Ok(value) = serde_json::from_str(&line) {
                    if tx.send(value).is_err() {
                        break;
                    }
                    ctx.request_repaint();
                }
            }
            ctx.request_repaint();
        });
        Ok(Self { child, stdin, lines })
    }

    fn write(&mut self, value: &Value) -> bool {
        let line = Zeroizing::new(format!("{value}\n"));
        self.stdin.write_all(line.as_bytes()).is_ok() && self.stdin.flush().is_ok()
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[derive(Default)]
struct Prefs {
    email: String,
    blocked_until: u64,
}

fn prefs_path() -> Option<PathBuf> {
    Some(PathBuf::from(std::env::var_os("APPDATA")?).join("LunaStore/prefs.json"))
}

impl Prefs {
    fn load() -> Self {
        let value: Value = prefs_path()
            .and_then(|p| std::fs::read(p).ok())
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        Self {
            email: value["email"].as_str().unwrap_or("").into(),
            blocked_until: value["blocked_until"].as_u64().unwrap_or(0),
        }
    }

    fn save(&self) {
        if let Some(path) = prefs_path() {
            let _ = std::fs::create_dir_all(path.parent().expect("parent"));
            let value = json!({"email":self.email,"blocked_until":self.blocked_until});
            let _ = std::fs::write(path, value.to_string());
        }
    }
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

fn message(code: &str, apple: Option<i64>) -> String {
    let text = match code {
        "driver" => "Ouvre « Appareils Apple » sous Windows puis réessaie.",
        "usb" => "Branche et déverrouille l’iPhone avec un câble USB de données.",
        "trust" => "Déverrouille l’iPhone et accepte « Faire confiance ».",
        "device" => "L’iPhone connecté a changé.",
        "auth" => "Connexion Apple interrompue. Vérifie le réseau, le compte et la double authentification.",
        "anisette" => "Le service Anisette est indisponible.",
        "locked" => "Apple a verrouillé ce compte. N’essaie plus : déverrouille-le sur iforgot.apple.com.",
        "rate" => "Apple limite les connexions. Attends au moins 30 minutes.",
        "password" => "Apple refuse l’identifiant ou le mot de passe. Vérifie-les avant de réessayer.",
        "consent" => "Saisis ton compte Apple et ton mot de passe.",
        "teams" => "Aucune équipe. Vérifie les accords sur developer.apple.com.",
        "session" => "Session Apple expirée. Reconnecte-toi.",
        "register" => "Apple n’a pas enregistré cet iPhone. Vérifie les quotas du compte.",
        "cert_quota" => "Limite de certificats atteinte (un seul avec un compte gratuit). Révoque l’ancien, depuis LunaStore ou avec iloader.",
        "cert_pending" => "Certificat demandé mais pas encore visible. Attends quelques minutes.",
        "appids" => "Apple refuse l’identifiant. Le quota d’App IDs est sans doute atteint.",
        "provision" => "Impossible d’obtenir le profil auprès d’Apple.",
        "appgroup" => "Apple refuse le groupe partagé dont LiveContainer a besoin.",
        "profile" => "Profil invalide pour cet iPhone, cette app ou ce certificat.",
        "bundle" => "Structure de l’application incompatible.",
        "sign" => "La signature a échoué.",
        "install" => "Installation refusée. Vérifie le mode développeur, la place et les quotas.",
        "share" => "LunaStore est installée, mais l’iPhone n’a pas reçu la clé de signature. Reclique sur Installer.",
        "lookup" => "Impossible de confirmer l’installation. Vérifie l’iPhone.",
        "pair_code" => "Code invalide ou expiré. Génère un nouveau code dans LunaStore.",
        "not_installed" => "LunaStore n’est pas installé sur cet iPhone.",
        "container" => "Ouvre LunaStore sur l’iPhone déverrouillé, mode développeur activé.",
        "remote" => "Jumelage indisponible. Déverrouille l’iPhone et vérifie la confiance.",
        "timeout" => "Délai dépassé.",
        _ => "Échec de l’opération.",
    };
    match apple {
        Some(n) => format!("{text} (Apple {n}, {code})"),
        None => format!("{text} ({code})"),
    }
}

struct App {
    ctx: egui::Context,
    worker: Option<Worker>,
    jobs: VecDeque<Job>,
    prefs: Prefs,
    phones: Vec<(String, String)>,
    phone: usize,
    ipa: Option<PathBuf>,
    password: String,
    connected: bool,
    teams: Vec<(String, String)>,
    team: usize,
    install_after_login: bool,
    preparing: Option<mpsc::Receiver<Result<ipa::Prepared, String>>>,
    work: Option<PathBuf>,
    prompt: Option<Value>,
    code: String,
    pair_code: String,
    apple_code: Option<i64>,
    status: String,
    failed: bool,
    progress: Option<f32>,
    last_poll: Instant,
}

impl App {
    fn new(cc: &eframe::CreationContext) -> Self {
        style(&cc.egui_ctx);
        // The IPA shipped next to the program is preselected, any other can replace it.
        let ipa = std::env::current_exe()
            .ok()
            .and_then(|p| Some(p.parent()?.join("LunaStore.ipa")))
            .filter(|p| p.is_file());
        let mut app = Self {
            ctx: cc.egui_ctx.clone(),
            worker: None,
            jobs: VecDeque::new(),
            prefs: Prefs::load(),
            phones: vec![],
            phone: 0,
            ipa,
            password: String::new(),
            connected: false,
            teams: vec![],
            team: 0,
            install_after_login: false,
            preparing: None,
            work: None,
            prompt: None,
            code: String::new(),
            pair_code: String::new(),
            apple_code: None,
            status: String::new(),
            failed: false,
            progress: None,
            last_poll: Instant::now(),
        };
        app.request(Job::Phones, json!({"op":"phones"}));
        if !app.prefs.email.is_empty() {
            app.request(Job::Resume, json!({"op":"resume"}));
        }
        app
    }

    fn say(&mut self, text: impl Into<String>, failed: bool) {
        self.status = text.into();
        self.failed = failed;
    }

    fn request(&mut self, job: Job, value: Value) {
        if self.worker.is_none() {
            self.jobs.clear();
            self.connected = false;
            self.worker = Worker::start(&self.ctx).ok();
        }
        if self.worker.as_mut().is_some_and(|w| w.write(&value)) {
            self.jobs.push_back(job);
        } else {
            self.worker = None;
            self.say("Le moteur ne démarre pas. Relance LunaStore.", true);
        }
    }

    /// Something the user is waiting for is running. Device polling does not count.
    fn busy(&self) -> bool {
        self.preparing.is_some() || self.jobs.iter().any(|j| *j != Job::Phones)
    }

    fn pause_left(&self) -> u64 {
        self.prefs.blocked_until.saturating_sub(now()).min(LOGIN_PAUSE)
    }

    fn install_clicked(&mut self) {
        self.apple_code = None;
        if self.connected {
            return self.prepare();
        }
        self.install_after_login = true;
        self.say("Connexion à Apple…", false);
        let password = std::mem::take(&mut self.password);
        let email = self.prefs.email.trim().to_owned();
        self.request(
            Job::Login,
            json!({"op":"login","email":email,"password":password,"consent":true,"remember":true}),
        );
    }

    fn prepare(&mut self) {
        let (Some(ipa), Some((team, _))) = (self.ipa.clone(), self.teams.get(self.team).cloned())
        else {
            return;
        };
        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let work = std::env::temp_dir().join(format!("luna-{unique}"));
        if std::fs::create_dir(&work).is_err() {
            return self.say("Impossible de créer le dossier temporaire.", true);
        }
        self.work = Some(work.clone());
        let (tx, rx) = mpsc::channel();
        let ctx = self.ctx.clone();
        std::thread::spawn(move || {
            let _ = tx.send(ipa::prepare(&ipa, &team, &work));
            ctx.request_repaint();
        });
        self.preparing = Some(rx);
        self.progress = Some(0.05);
        self.say("Lecture de l’IPA…", false);
    }

    fn cleanup(&mut self) {
        if let Some(work) = self.work.take() {
            let _ = std::fs::remove_dir_all(work);
        }
    }

    fn receive(&mut self) {
        if let Some(result) = self.preparing.as_ref().and_then(|rx| rx.try_recv().ok()) {
            self.preparing = None;
            match (result, self.phones.get(self.phone).cloned(), self.teams.get(self.team).cloned()) {
                (Ok(app), Some((device, _)), Some((team, _))) => self.request(
                    Job::Install,
                    json!({"op":"install","team":team,"device":device,"path":app.app,
                           "targets":app.targets,"progress":true}),
                ),
                (Err(why), ..) => {
                    self.progress = None;
                    self.cleanup();
                    self.say(why, true);
                }
                _ => {
                    self.progress = None;
                    self.cleanup();
                    self.say(message("usb", None), true);
                }
            }
        }
        loop {
            let Some(worker) = &self.worker else { return };
            match worker.lines.try_recv() {
                Ok(value) => self.line(value),
                Err(mpsc::TryRecvError::Empty) => return,
                Err(mpsc::TryRecvError::Disconnected) => {
                    self.worker = None;
                    self.jobs.clear();
                    self.connected = false;
                    self.progress = None;
                    self.prompt = None;
                    self.cleanup();
                    return self.say("Le moteur s’est arrêté. Reconnecte-toi.", true);
                }
            }
        }
    }

    fn line(&mut self, value: Value) {
        if let Some(n) = value["apple_code"].as_i64() {
            self.apple_code = Some(n);
        } else if value.get("prompt").is_some() {
            self.code.clear();
            self.prompt = Some(value);
        } else if let Some(stage) = value["stage"].as_str() {
            let (at, text) = match stage {
                "provision" => (0.2, "Certificat et profil chez Apple…"),
                "sign" => (0.45, "Signature…"),
                _ => (0.6, "Installation sur l’iPhone…"),
            };
            self.progress = Some(at);
            self.say(text, false);
        } else if let Some(percent) = value["progress"].as_u64() {
            self.progress = Some(0.6 + 0.4 * percent.min(100) as f32 / 100.0);
        } else if let Some(job) = self.jobs.pop_front() {
            match value["error"].as_str() {
                Some(code) => self.failure(job, code),
                None => self.success(job, &value["ok"]),
            }
        }
    }

    fn failure(&mut self, job: Job, code: &str) {
        match job {
            // Polling and the silent reconnection stay quiet, except for a missing driver.
            Job::Phones => {
                self.phones.clear();
                if code == "driver" && !self.busy() {
                    self.say(message(code, None), true);
                }
                return;
            }
            Job::Resume => return,
            Job::Login => {
                self.install_after_login = false;
                self.prefs.blocked_until = now() + LOGIN_PAUSE;
                self.prefs.save();
            }
            Job::Install => {
                self.cleanup();
                if code == "session" {
                    self.connected = false;
                }
            }
            _ => {}
        }
        self.progress = None;
        self.prompt = None;
        let apple = self.apple_code.take();
        self.say(message(code, apple), true);
    }

    fn success(&mut self, job: Job, ok: &Value) {
        match job {
            Job::Phones => {
                let selected = self.phones.get(self.phone).map(|p| p.0.clone());
                self.phones = ok
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|p| {
                        let id = p["id"].as_str()?;
                        let tail = &id[id.len().saturating_sub(6)..];
                        let name = p["name"].as_str().unwrap_or("iPhone (à déverrouiller)");
                        Some((id.to_owned(), format!("{name}  ·  …{tail}")))
                    })
                    .collect();
                self.phone = self
                    .phones
                    .iter()
                    .position(|p| Some(&p.0) == selected.as_ref())
                    .unwrap_or(0);
            }
            Job::Resume | Job::Login => {
                self.teams = ok
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|t| {
                        let id = t["team"].as_str()?;
                        Some((id.to_owned(), t["name"].as_str().unwrap_or(id).to_owned()))
                    })
                    .collect();
                self.team = 0;
                self.connected = !self.teams.is_empty();
                self.prompt = None;
                if job == Job::Login {
                    self.prefs.blocked_until = 0;
                    self.prefs.save();
                    let go = std::mem::take(&mut self.install_after_login);
                    if go && self.teams.len() == 1 {
                        self.prepare();
                    } else {
                        self.say("Connecté. Choisis l’équipe puis installe.", false);
                    }
                }
            }
            Job::Install => {
                self.cleanup();
                self.progress = None;
                let days = ok["profiles"][0]["expiry"]
                    .as_u64()
                    .map(|e| (e.saturating_sub(now()) + 43_200) / 86_400);
                let mut text = match days {
                    Some(d) => format!("Installé et vérifié. Valable encore {d} jours."),
                    None => "Installé et vérifié.".into(),
                };
                if ok["noExtensions"] == true {
                    text += " Sans les extensions de LiveContainer, Apple ayant refusé leurs identifiants : réinstalle dans une semaine pour les avoir.";
                }
                self.say(text, false);
            }
            Job::Pair => self.say("iPhone jumelé. Touche « Vérifier le jumelage » dans LunaStore.", false),
            Job::Logout => {
                self.connected = false;
                self.teams.clear();
                self.say("Déconnecté.", false);
            }
        }
    }

    fn second_factor(&mut self, ctx: &egui::Context) {
        let Some(prompt) = self.prompt.clone() else { return };
        let mut answer = None;
        egui::Modal::new(egui::Id::new("2fa")).show(ctx, |ui| {
            ui.set_width(300.0);
            ui.heading("Vérification Apple");
            if prompt["prompt"] == "code" {
                if prompt["failed"] == true {
                    ui.colored_label(ui.visuals().error_fg_color, "Code refusé.");
                }
                ui.label("Saisis le code à six chiffres.");
                let field = ui.add(
                    egui::TextEdit::singleline(&mut self.code)
                        .char_limit(6)
                        .desired_width(f32::INFINITY)
                        .font(egui::TextStyle::Heading),
                );
                if ui.memory(|m| m.focused().is_none()) {
                    field.request_focus();
                }
                let ready = self.code.len() == 6 && self.code.bytes().all(|c| c.is_ascii_digit());
                let enter = ui.input(|i| i.key_pressed(egui::Key::Enter));
                if primary(ui, ready, "Valider") || (ready && enter) {
                    answer = Some(json!({"code":self.code}));
                }
            } else if ui.button("Envoyer sur mes appareils Apple").clicked() {
                answer = Some(json!({"method":"devices"}));
            }
            for number in prompt["numbers"].as_array().into_iter().flatten() {
                let text = format!("SMS au numéro finissant par {}", number["suffix"].to_string().trim_matches('"'));
                if ui.button(text).clicked() {
                    answer = Some(json!({"sms":number["id"]}));
                }
            }
            if ui.button("Annuler").clicked() {
                answer = Some(json!({}));
            }
        });
        if let Some(value) = answer {
            self.prompt = None;
            if let Some(worker) = &mut self.worker {
                worker.write(&value);
            }
        }
    }

    fn window(&mut self, ui: &mut egui::Ui) {
        let busy = self.busy();
        let width = ui.available_width();
        ui.label(RichText::new("LunaStore").size(24.0).strong());

        section(ui, "iPhone");
        ui.add_enabled_ui(!busy, |ui| {
            let selected = self
                .phones
                .get(self.phone)
                .map_or("Aucun iPhone en USB", |p| p.1.as_str())
                .to_owned();
            egui::ComboBox::from_id_salt("phone")
                .width(width)
                .selected_text(selected)
                .show_ui(ui, |ui| {
                    for (i, (_, label)) in self.phones.iter().enumerate() {
                        ui.selectable_value(&mut self.phone, i, label);
                    }
                });
        });

        section(ui, "Application");
        let label = self
            .ipa
            .as_ref()
            .and_then(|p| p.file_name())
            .map_or("Glisse une IPA ici\nou clique pour choisir".into(), |n| {
                format!("{}\nGlisse une autre IPA ou clique", n.to_string_lossy())
            });
        let drop = egui::Button::new(label)
            .min_size(egui::vec2(width, 64.0))
            .wrap();
        if ui
            .vertical_centered_justified(|ui| ui.add_enabled(!busy, drop))
            .inner
            .clicked()
        {
            if let Some(path) = rfd::FileDialog::new()
                .add_filter("Application iOS", &["ipa"])
                .pick_file()
            {
                self.ipa = Some(path);
            }
        }

        section(ui, "Compte Apple");
        if self.connected {
            ui.horizontal(|ui| {
                ui.label(&self.prefs.email);
                if ui.add_enabled(!busy, egui::Button::new("Changer").small()).clicked() {
                    self.request(Job::Logout, json!({"op":"logout"}));
                }
            });
            if self.teams.len() > 1 {
                ui.add_enabled_ui(!busy, |ui| {
                    egui::ComboBox::from_id_salt("team")
                        .width(width)
                        .selected_text(&self.teams[self.team].1)
                        .show_ui(ui, |ui| {
                            for (i, (id, name)) in self.teams.iter().enumerate() {
                                ui.selectable_value(&mut self.team, i, format!("{name}  ·  {id}"));
                            }
                        });
                });
            }
        } else {
            ui.add_enabled_ui(!busy, |ui| {
                field(ui, &mut self.prefs.email, "Adresse e-mail", false);
                field(ui, &mut self.password, "Mot de passe", true);
                ui.label(
                    RichText::new(
                        "Le mot de passe n’est pas enregistré. La connexion passe par le service \
                         Anisette tiers mac-ani.jkcoxson.com.",
                    )
                    .small()
                    .weak(),
                );
            });
        }

        ui.add_space(14.0);
        let pause = if self.connected { 0 } else { self.pause_left() };
        let account = self.connected || (!self.prefs.email.trim().is_empty() && !self.password.is_empty());
        let ready = !busy && pause == 0 && account && self.ipa.is_some() && !self.phones.is_empty();
        let text = if pause > 0 {
            format!("Pause de sécurité · {} min", pause.div_ceil(60))
        } else {
            "Installer".into()
        };
        if primary(ui, ready, &text) {
            self.install_clicked();
        }
        if let Some(at) = self.progress {
            ui.add(egui::ProgressBar::new(at).desired_height(6.0).fill(ACCENT));
        }
        if !self.status.is_empty() {
            let color = if self.failed {
                ui.visuals().error_fg_color
            } else {
                ui.visuals().text_color()
            };
            ui.colored_label(color, &self.status);
        }

        ui.add_space(8.0);
        egui::CollapsingHeader::new("Jumeler LunaStore").show(ui, |ui| {
            ui.label("Pour signer sur l’iPhone : génère un code dans LunaStore, puis saisis-le ici.");
            field(ui, &mut self.pair_code, "Code à 8 chiffres", false);
            let code = self.pair_code.replace(' ', "");
            let ready = !busy
                && !self.phones.is_empty()
                && code.len() == 8
                && code.bytes().all(|c| c.is_ascii_digit());
            if ui.add_enabled(ready, egui::Button::new("Jumeler par USB")).clicked() {
                let device = self.phones[self.phone].0.clone();
                self.pair_code.clear();
                self.say("Jumelage…", false);
                self.request(
                    Job::Pair,
                    json!({"op":"prepare-phone","device":device,"code":code,"consent":true}),
                );
            }
        });
    }
}

fn section(ui: &mut egui::Ui, title: &str) {
    ui.add_space(10.0);
    ui.label(RichText::new(title).small().weak().strong());
}

fn field(ui: &mut egui::Ui, value: &mut String, hint: &str, secret: bool) {
    let label = ui.add(
        egui::TextEdit::singleline(value)
            .hint_text(hint)
            .password(secret)
            .desired_width(f32::INFINITY)
            .margin(egui::vec2(10.0, 7.0)),
    );
    label.widget_info(|| egui::WidgetInfo::labeled(egui::WidgetType::TextEdit, true, hint));
}

fn primary(ui: &mut egui::Ui, enabled: bool, text: &str) -> bool {
    let button = egui::Button::new(RichText::new(text).color(Color32::WHITE).size(15.0).strong())
        .fill(ACCENT)
        .min_size(egui::vec2(ui.available_width(), 40.0));
    ui.vertical_centered_justified(|ui| ui.add_enabled(enabled, button))
        .inner
        .clicked()
}

fn style(ctx: &egui::Context) {
    // Windows' own font, when present.
    if let Ok(bytes) = std::fs::read("C:/Windows/Fonts/segoeui.ttf") {
        let mut fonts = egui::FontDefinitions::default();
        fonts
            .font_data
            .insert("segoe".into(), egui::FontData::from_owned(bytes).into());
        fonts
            .families
            .entry(egui::FontFamily::Proportional)
            .or_default()
            .insert(0, "segoe".into());
        ctx.set_fonts(fonts);
    }
    ctx.all_styles_mut(|s| {
        s.spacing.item_spacing = egui::vec2(8.0, 7.0);
        s.spacing.button_padding = egui::vec2(12.0, 7.0);
        s.spacing.interact_size.y = 30.0;
        s.visuals.selection.bg_fill = ACCENT.gamma_multiply(0.55);
        s.visuals.selection.stroke.color = ACCENT;
        for w in [
            &mut s.visuals.widgets.inactive,
            &mut s.visuals.widgets.hovered,
            &mut s.visuals.widgets.active,
            &mut s.visuals.widgets.open,
        ] {
            w.corner_radius = 8.into();
        }
    });
}

impl eframe::App for App {
    fn update(&mut self, ctx: &egui::Context, _: &mut eframe::Frame) {
        self.receive();
        if self.jobs.is_empty()
            && self.preparing.is_none()
            && self.last_poll.elapsed() >= Duration::from_secs(3)
        {
            self.last_poll = Instant::now();
            self.request(Job::Phones, json!({"op":"phones"}));
        }
        // Wakes up for the device poll and the login pause countdown.
        ctx.request_repaint_after(Duration::from_secs(3));

        if let Some(path) = ctx.input(|i| i.raw.dropped_files.first().and_then(|f| f.path.clone())) {
            if !self.busy() && path.extension().is_some_and(|x| x.eq_ignore_ascii_case("ipa")) {
                self.ipa = Some(path);
            }
        }
        if ctx.input(|i| i.viewport().close_requested()) && self.jobs.contains(&Job::Install) {
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
            self.say("Installation en cours, attends la fin avant de fermer.", true);
        }
        let frame = egui::Frame::central_panel(&ctx.style()).inner_margin(22);
        egui::CentralPanel::default().frame(frame).show(ctx, |ui| {
            egui::ScrollArea::vertical().show(ui, |ui| self.window(ui));
        });
        self.second_factor(ctx);
    }

    fn on_exit(&mut self, _: Option<&eframe::glow::Context>) {
        self.cleanup();
    }
}

pub fn run() {
    let icon = eframe::icon_data::from_png_bytes(include_bytes!(
        "../../../Resources/Assets.xcassets/AppIcon.appiconset/Luna.png"
    ));
    let mut viewport = egui::ViewportBuilder::default()
        .with_inner_size([400.0, 580.0])
        .with_min_inner_size([340.0, 480.0])
        .with_drag_and_drop(true);
    if let Ok(icon) = icon {
        viewport = viewport.with_icon(icon);
    }
    let options = eframe::NativeOptions {
        viewport,
        ..Default::default()
    };
    if let Err(error) = eframe::run_native("LunaStore", options, Box::new(|cc| Ok(Box::new(App::new(cc))))) {
        rfd::MessageDialog::new()
            .set_title("LunaStore")
            .set_description(format!("La fenêtre ne peut pas s’ouvrir : {error}"))
            .show();
    }
}
