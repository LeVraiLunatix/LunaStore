// Shared signing engine. No logging of Apple responses.
use apple_codesign_quick::{
    BundleSigningSettings, ProvisioningProfile, RustCryptoCmsSigner, sign_bundle,
};
use der::Encode;
use idevice::{
    IdeviceService,
    installation_proxy::InstallationProxyClient,
    provider::UsbmuxdProvider,
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection, UsbmuxdDevice},
};
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::{
        apple_account::{TwoFactorCallbackParams, TwoFactorCallbackResponse as Answer},
        builder::AppleAccountBuilder,
    },
    dev::developer_session::{
        AppIdsApi, CertificatesApi, DeveloperSession, DeveloperTeam, DevicesApi, TeamsApi,
    },
    sideload::{
        application::Application, builder::ExtensionsBehavior, cert_identity::CertificateIdentity,
        install::install_app,
    },
    util::{device::IdeviceInfo, keyring_storage::KeyringStorage},
};
use plist::{Dictionary, Value as P};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    io::{self, Write},
    path::PathBuf,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use zeroize::Zeroizing;

type Result<T> = std::result::Result<T, &'static str>;

mod identity;

#[cfg(not(feature = "mobile"))]
fn send(value: Value) {
    println!("{value}");
    let _ = io::stdout().flush();
}

#[cfg(not(feature = "mobile"))]
fn receive() -> Option<Value> {
    let mut line = Zeroizing::new(String::new());
    io::stdin().read_line(&mut line).ok()?;
    serde_json::from_str(&line).ok()
}

fn field<'a>(v: &'a Value, k: &str) -> Result<&'a str> {
    v[k].as_str().filter(|s| !s.is_empty()).ok_or("input")
}

#[cfg(not(feature = "mobile"))]
async fn devices() -> Result<Vec<UsbmuxdDevice>> {
    let mut service = UsbmuxdConnection::default().await.map_err(|_| "driver")?;
    let list = service.get_devices().await.map_err(|_| "driver")?;
    Ok(list
        .into_iter()
        .filter(|d| matches!(d.connection_type, Connection::Usb))
        .collect())
}

#[cfg(not(feature = "mobile"))]
async fn connected(id: &str) -> Result<(UsbmuxdProvider, IdeviceInfo)> {
    let phone = devices()
        .await?
        .into_iter()
        .find(|d| d.udid == id)
        .ok_or("usb")?;
    let provider = phone.to_provider(UsbmuxdAddr::default(), "LunaStore");
    let info = IdeviceInfo::from_device(&provider)
        .await
        .map_err(|_| "trust")?;
    if !info.udid.eq_ignore_ascii_case(id) {
        return Err("device");
    }
    Ok((provider, info))
}

fn second_factor(params: TwoFactorCallbackParams) -> Answer {
    let sms: Vec<_> = params
        .numbers
        .iter()
        .map(|n| json!({"id":n.id,"suffix":n.last_two_digits}))
        .collect();
    send(
        json!({"prompt":if params.unknown{"method"}else{"code"},"failed":params.last_error.is_some(),"numbers":sms}),
    );
    let Some(mut response) = receive() else {
        return Answer::Abort;
    };
    if response["method"] == "devices" && params.unknown {
        return Answer::SendToDevices;
    }
    if let Some(number) = response["sms"].as_u64() {
        if params.numbers.iter().any(|n| u64::from(n.id) == number) {
            return Answer::SendSms(number as u32);
        }
    }
    if let Value::String(code) = response["code"].take() {
        if !params.unknown && code.len() == 6 && code.bytes().all(|c| c.is_ascii_digit()) {
            return Answer::SubmitCode(code);
        }
    }
    Answer::Abort
}

// Apple's reason is dropped here on purpose: only a coarse code leaves the worker.
// "locked" must make the UI stop retrying, each extra attempt keeps the account locked.
// shortcut: matched on text and GrandSlam codes seen in the wild, unverified against Apple; extend when a new wording shows up.
fn auth_code(chain: &str) -> &'static str {
    let c = chain.to_ascii_lowercase();
    if ["-20209", "locked", "disabled", "unlock"].iter().any(|k| c.contains(k)) {
        "locked"
    } else if c.contains("429") || c.contains("too many") {
        "rate"
    } else if ["-22406", "-20101"].iter().any(|k| c.contains(k)) {
        "password"
    } else if c.contains("anisette") {
        "anisette"
    } else {
        "auth"
    }
}

#[test]
fn auth_codes() {
    assert_eq!(auth_code("Auth error -20209: This Apple Account has been locked"), "locked");
    assert_eq!(auth_code("Received 429 Too Many Requests, no retries left"), "rate");
    assert_eq!(auth_code("Auth error -22406: Your Apple Account or password is incorrect"), "password");
    assert_eq!(auth_code("Failed to get anisette client info"), "anisette");
    assert_eq!(auth_code("No 2FA code provided, aborting"), "auth");
}

struct Login {
    email: String,
    session: DeveloperSession,
    teams: Vec<DeveloperTeam>,
}

async fn login(request: &mut Value) -> Result<Login> {
    let email = field(request, "email")?.to_owned();
    let Value::String(pw) = request["password"].take() else {
        return Err("input");
    };
    let pw = Zeroizing::new(pw);
    if pw.is_empty() || request["consent"] != true {
        return Err("consent");
    }
    let provider = RemoteV3AnisetteProvider::default()
        .map_err(|_| "anisette")?
        .set_storage(Box::new(KeyringStorage::new(
            "LunaStore.Anisette".to_string(),
        )));
    let mut account = AppleAccountBuilder::new(&email)
        .err_429_retries(None)
        .anisette_provider(provider)
        .login(&pw, |params| async move { Ok(second_factor(params)) })
        .await
        .map_err(|e| auth_code(&format!("{e:?}")))?;
    drop(pw);
    #[cfg(not(feature = "mobile"))]
    let mut session = DeveloperSession::from_account(&mut account)
        .await
        .map_err(|_| "session")?;
    #[cfg(feature = "mobile")]
    let (mut session, saved) = phone_session(&mut account, &email).await?;
    let teams = session.list_teams().await.map_err(|_| "teams")?;
    if teams.is_empty() {
        return Err("teams");
    }
    #[cfg(feature = "mobile")]
    if request["remember"] == true {
        use isideload::util::storage::SideloadingStorage;
        session_store()
            .store("apple", &saved)
            .map_err(|_| "session_save")?;
    }
    Ok(Login {
        email,
        session,
        teams,
    })
}

fn digest(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn validate_profile(
    profile: &ProvisioningProfile,
    team: &str,
    id: &str,
    device: &str,
    cert: &[u8],
) -> Result<(Dictionary, Value)> {
    let p = profile.plist();
    let matches_device = p
        .get("ProvisionedDevices")
        .and_then(P::as_array)
        .is_some_and(|a| {
            a.iter()
                .filter_map(P::as_string)
                .any(|s| s.eq_ignore_ascii_case(device))
        });
    let matches_cert = p
        .get("DeveloperCertificates")
        .and_then(P::as_array)
        .is_some_and(|a| a.iter().filter_map(P::as_data).any(|d| d == cert));
    let expiration = SystemTime::from(
        p.get("ExpirationDate")
            .and_then(P::as_date)
            .ok_or("profile")?,
    );
    let uuid = p.get("UUID").and_then(P::as_string).ok_or("profile")?;
    let ent = profile.entitlements();
    let app_id = ent
        .get("application-identifier")
        .and_then(P::as_string)
        .ok_or("profile")?;
    if profile.team_id() != team
        || !matches_device
        || !matches_cert
        || expiration <= SystemTime::now()
        || app_id.split_once('.').map(|x| x.1) != Some(id)
    {
        return Err("profile");
    }
    // Do not copy arbitrary entitlements from a source or a wildcard profile.
    let mut minimal = Dictionary::new();
    for key in [
        "application-identifier",
        "com.apple.developer.team-identifier",
        "get-task-allow",
    ] {
        if let Some(value) = ent.get(key) {
            minimal.insert(key.into(), value.clone());
        }
    }
    if ent.contains_key("keychain-access-groups") {
        minimal.insert(
            "keychain-access-groups".into(),
            P::Array(vec![P::String(app_id.to_owned())]),
        );
    }
    let expiry = expiration
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "profile")?
        .as_secs();
    Ok((
        minimal,
        json!({"id":id,"expiry":expiry,"uuid":uuid,"certificate":digest(cert)}),
    ))
}

async fn install(account: &mut Login, team: &DeveloperTeam, request: &Value) -> Result<Value> {
    let device = field(request, "device")?;
    #[cfg(not(feature = "mobile"))]
    let (provider, info) = connected(device).await?;
    #[cfg(feature = "mobile")]
    let (mut link, info) = local_link(request).await?;
    if !info.udid.eq_ignore_ascii_case(device) {
        return Err("device");
    }
    let path = PathBuf::from(field(request, "path")?);
    if !path.is_dir() || path.extension().and_then(|s| s.to_str()) != Some("app") {
        return Err("bundle");
    }
    let app = Application::new(path.clone()).map_err(|_| "bundle")?;
    let primary = app.main_bundle_id().map_err(|_| "bundle")?;
    let build = app
        .bundle
        .app_info
        .get("CFBundleVersion")
        .and_then(P::as_string)
        .ok_or("bundle")?
        .to_string();
    let targets: Vec<String> =
        serde_json::from_value(request["targets"].clone()).map_err(|_| "input")?;
    let prefix = format!("ls.{}.", team.team_id.to_lowercase());
    #[cfg(feature = "mobile")]
    let own = request["selfRenewal"] == true
        && targets.len() == 1
        && primary.to_ascii_lowercase().contains("lunastore")
        && path.join("LunaSeed.ipa").is_file();
    #[cfg(not(feature = "mobile"))]
    let own = false;
    if targets.first() != Some(&primary)
        || (!primary.starts_with(&prefix) && !own)
        || app.bundle.app_extensions().len() + 1 != targets.len()
        || !targets.iter().skip(1).all(|t| {
            t.starts_with(&(primary.clone() + "."))
                && app
                    .bundle
                    .app_extensions()
                    .iter()
                    .any(|e| e.bundle_identifier() == Some(t.as_str()))
        })
    {
        return Err("bundle");
    }
    send(json!({"stage":"provision"}));
    let identity = identity::resolve(&mut account.session, team, &account.email).await?;
    let cert = identity.certificate.to_der().map_err(|_| "cert_format")?;
    let session = &mut account.session;
    session
        .ensure_device_registered(team, &info.name, &info.udid, None)
        .await
        .map_err(|_| "register")?;
    let ids = app
        .register_app_ids(&ExtensionsBehavior::RegisterAll, session, team)
        .await
        .map_err(|_| "appids")?;
    let mut profiles = Vec::new();
    let mut receipt = Vec::new();
    for target in &targets {
        let id = ids
            .iter()
            .find(|entry| &entry.identifier == target)
            .ok_or("appids")?;
        let data = session
            .download_team_provisioning_profile(team, id, None)
            .await
            .map_err(|_| "provision")?;
        let profile =
            ProvisioningProfile::parse(data.encoded_profile.as_ref()).map_err(|_| "profile")?;
        let (ent, record) = validate_profile(&profile, &team.team_id, target, device, &cert)?;
        profiles.push((target, ent, data, profile));
        receipt.push(record);
    }
    send(json!({"stage":"sign"}));
    let chain = identity
        .profile_to_certificate_chain(&profiles[0].3)
        .map_err(|_| "cert_chain")?;
    let signer = RustCryptoCmsSigner::new(identity.private_key, identity.certificate, chain);
    let mut settings =
        BundleSigningSettings::new(&team.team_id, profiles[0].1.clone(), Some(&signer));
    settings.embedded_mobileprovision = Some(profiles[0].2.encoded_profile.as_ref());
    for (id, ent, data, _) in profiles.iter().skip(1) {
        settings
            .embedded_mobileprovisions_by_bundle_id
            .insert((*id).clone(), data.encoded_profile.as_ref());
        settings
            .entitlements_by_bundle_id
            .insert((*id).clone(), ent.clone());
    }
    sign_bundle(&path, &settings).map_err(|_| "sign")?;
    send(json!({"stage":"install"}));
    #[cfg(feature = "mobile")]
    let mut proxy = {
        isideload::sideload::install::install_app_rsd(&mut link.0, &mut link.1, &path, |_| {})
            .await
            .map_err(|_| "install")?;
        InstallationProxyClient::connect_rsd(&mut link.0, &mut link.1)
            .await
            .map_err(|_| "lookup")?
    };
    #[cfg(not(feature = "mobile"))]
    let mut proxy = {
        install_app(&provider, &path, |_| {})
            .await
            .map_err(|_| "install")?;
        InstallationProxyClient::connect(&provider)
            .await
            .map_err(|_| "lookup")?
    };
    let apps = proxy
        .get_apps(None, Some(vec![primary.clone()]))
        .await
        .map_err(|_| "lookup")?;
    if apps
        .get(&primary)
        .and_then(P::as_dictionary)
        .and_then(|p| p.get("CFBundleVersion"))
        .and_then(P::as_string)
        != Some(build.as_str())
    {
        return Err("lookup");
    }
    Ok(json!({"team":team.team_id,"profiles":receipt}))
}

#[cfg(not(feature = "mobile"))]
async fn provision_phone(id: &str, code: &str) -> Result<Value> {
    use idevice::{
        afc::opcode::AfcFopenMode,
        house_arrest::HouseArrestClient,
        remote_pairing::{RemotePairingLockdownService, RpPairingFile},
    };
    if code.len() != 8 || !code.bytes().all(|c| c.is_ascii_digit()) {
        return Err("pair_code");
    }
    let (provider, _) = connected(id).await?;
    let mut proxy = InstallationProxyClient::connect(&provider)
        .await
        .map_err(|_| "lookup")?;
    let all = proxy
        .get_apps(Some("User"), None)
        .await
        .map_err(|_| "lookup")?;
    let candidates: Vec<_> = all
        .iter()
        .filter(|(bid, app)| {
            bid.to_ascii_lowercase().contains("lunastore")
                && app.as_dictionary().is_some_and(|p| {
                    ["CFBundleExecutable", "CFBundleName"]
                        .iter()
                        .any(|k| p.get(*k).and_then(P::as_string) == Some("LunaStore"))
                })
        })
        .map(|(bid, _)| bid.to_owned())
        .collect();
    if candidates.is_empty() {
        return Err("not_installed");
    }
    // This operation is available to the local UI only. Never return the key to the Python process.
    let mut selected = None;
    let mut accessible = false;
    for bundle in candidates {
        let house = HouseArrestClient::connect(&provider)
            .await
            .map_err(|_| "container")?;
        let Ok(mut container) = house.vend_container(bundle).await else {
            continue;
        };
        accessible = true;
        let challenge = {
            let Ok(mut f) = container
                .open("tmp/LunaSetup.txt", AfcFopenMode::RdOnly)
                .await
            else {
                continue;
            };
            let bytes = f.read_n(128).await;
            let _ = f.close().await;
            bytes
        };
        if challenge
            .as_deref()
            .is_ok_and(|bytes| valid_challenge(bytes, code, SystemTime::now()))
        {
            if selected.is_some() {
                return Err("pair_code");
            }
            selected = Some(container);
        }
    }
    let mut container = selected.ok_or(if accessible { "pair_code" } else { "container" })?;
    container
        .remove("tmp/LunaSetup.txt")
        .await
        .map_err(|_| "pair_code")?;
    let hostname = format!("LunaStore-{}", &digest(id.as_bytes())[..12]);
    let service = RemotePairingLockdownService::connect(&provider)
        .await
        .map_err(|_| "remote")?;
    let mut client = service.into_client(&hostname).map_err(|_| "remote")?;
    let mut keys = RpPairingFile::generate(&hostname);
    // Apple's trusted USB lockdown transport uses the local pairing PIN.
    client
        .connect(&mut keys, async || "000000".to_owned())
        .await
        .map_err(|_| "remote")?;
    let data = Zeroizing::new(keys.to_bytes());
    let path = "tmp/LunaPair.plist";
    let pending = "tmp/LunaPair.pending";
    let mut f = container
        .open(pending, AfcFopenMode::WrOnly)
        .await
        .map_err(|_| "container")?;
    f.write_entire(&data).await.map_err(|_| "container")?;
    f.close().await.map_err(|_| "container")?;
    let _ = container.remove(path).await;
    container
        .rename(pending, path)
        .await
        .map_err(|_| "container")?;
    Ok(json!(true))
}

#[cfg(not(feature = "mobile"))]
fn valid_challenge(input: &[u8], code: &str, now: SystemTime) -> bool {
    let Ok(data) = std::str::from_utf8(input) else {
        return false;
    };
    let Some((date, hash)) = data.split_once('|') else {
        return false;
    };
    let Ok(start) = date.parse::<u64>() else {
        return false;
    };
    let now = now.duration_since(UNIX_EPOCH).unwrap_or_default().as_secs();
    start <= now + 30
        && now <= start.saturating_add(300)
        && hash == digest(format!("LunaStore|{date}|{code}").as_bytes())
}

async fn handle(mut req: Value, state: &mut Option<Login>) -> Result<Value> {
    match field(&req, "op")? {
        "logout" => {
            *state = None;
            #[cfg(feature = "mobile")]
            clear_session()?;
            Ok(json!(true))
        }
        #[cfg(feature = "mobile")]
        "local" => {
            let (_, info) = local_link(&req).await?;
            Ok(json!(info.udid))
        }
        #[cfg(not(feature = "mobile"))]
        "devices" => Ok(json!(
            devices().await?.iter().map(|d| &d.udid).collect::<Vec<_>>()
        )),
        #[cfg(not(feature = "mobile"))]
        "prepare-phone" if req["consent"] == true => {
            provision_phone(field(&req, "device")?, field(&req, "code")?).await
        }
        #[cfg(not(feature = "mobile"))]
        "probe" => {
            connected(field(&req, "device")?).await?;
            Ok(json!(true))
        }
        "login" | "resume" => {
            *state = None;
            #[cfg(feature = "mobile")]
            let account = if req["op"] == "resume" {
                restore_session().await?
            } else {
                clear_session()?;
                login(&mut req).await?
            };
            #[cfg(not(feature = "mobile"))]
            let account = login(&mut req).await?;
            let result = json!(
                account
                    .teams
                    .iter()
                    .map(|t| json!({"team":t.team_id,"name":t.name}))
                    .collect::<Vec<_>>()
            );
            *state = Some(account);
            Ok(result)
        }
        "status" | "install" | "certificates" => {
            let login = state.as_mut().ok_or("session")?;
            let team_id = field(&req, "team")?;
            let team = login
                .teams
                .iter()
                .find(|t| t.team_id == team_id)
                .cloned()
                .ok_or("teams")?;
            if req["op"] == "install" {
                return install(login, &team, &req).await;
            }
            if req["op"] == "certificates" {
                return identity::inspect(&mut login.session, &team, &login.email).await;
            }
            #[cfg(not(feature = "mobile"))]
            connected(field(&req, "device")?).await?;
            #[cfg(feature = "mobile")]
            if local_link(&req).await?.1.udid != field(&req, "device")? {
                return Err("device");
            }
            let certs = login
                .session
                .list_ios_certs(&team)
                .await
                .map_err(|_| "session")?;
            Ok(json!(
                certs
                    .into_iter()
                    .filter_map(|c| c.cert_content.map(|data| digest(data.as_ref())))
                    .collect::<Vec<_>>()
            ))
        }
        _ => Err("input"),
    }
}

#[cfg(not(feature = "mobile"))]
#[test]
fn usb_code_is_bound_and_expires() {
    let value = format!("1000|{}", digest(b"LunaStore|1000|00123456"));
    let time = UNIX_EPOCH + Duration::from_secs(1100);
    assert!(valid_challenge(value.as_bytes(), "00123456", time));
    assert!(!valid_challenge(value.as_bytes(), "00123457", time));
    assert!(!valid_challenge(
        value.as_bytes(),
        "00123456",
        time + Duration::from_secs(201)
    ));
    assert!(!valid_challenge(b"wrong", "00123456", time));
}

#[cfg(not(feature = "mobile"))]
#[tokio::main]
async fn main() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    if isideload::init().is_err() {
        return;
    }
    let mut state = None;
    while let Some(request) = receive() {
        let limit = match request["op"].as_str() {
            Some("install") => 780,
            Some("login") => 300,
            Some("prepare-phone") => 90,
            Some("status" | "certificates") => 50,
            _ => 12,
        };
        let response =
            match tokio::time::timeout(Duration::from_secs(limit), handle(request, &mut state))
                .await
            {
                Ok(Ok(value)) => json!({"ok":value}),
                Ok(Err(code)) => json!({"error":code}),
                Err(_) => json!({"error":"timeout"}),
            };
        send(response)
    }
}

#[cfg(not(feature = "mobile"))]
#[test]
#[ignore = "Requires a disposable copy of the Actions build in LUNA_TEST_APP"]
fn offline_macho() {
    let path = PathBuf::from(std::env::var_os("LUNA_TEST_APP").unwrap());
    let app = Application::new(path.clone()).unwrap();
    assert_eq!(
        app.main_bundle_id().unwrap(),
        "ls.abcdefghij.app.lunastore.lunastore"
    );
    let settings = BundleSigningSettings::new("ABCDEFGHIJ", Dictionary::new(), None);
    sign_bundle(&path, &settings).unwrap();
    assert!(path.join("_CodeSignature/CodeResources").is_file());
    let executable = std::fs::read(path.join("LunaStore")).unwrap();
    assert!(executable.windows(4).any(|p| p == [0xfa, 0xde, 0x0c, 0xc0]));
}
