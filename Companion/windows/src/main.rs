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
        apple_account::{
            AppToken, AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse as Answer,
        },
        builder::AppleAccountBuilder,
    },
    dev::developer_session::{
        AppIdsApi, CertificatesApi, DeveloperSession, DeveloperTeam, DevicesApi, TeamsApi,
    },
    dev::app_groups::AppGroupsApi,
    sideload::{
        application::Application, builder::ExtensionsBehavior, cert_identity::CertificateIdentity,
        install::install_app,
    },
    util::{
        device::IdeviceInfo, storage::SideloadingStorage,
    },
};
#[cfg(not(target_os = "ios"))]
use isideload::util::keyring_storage::KeyringStorage;
#[cfg(target_os = "ios")]
mod ios_keychain;
#[cfg(target_os = "ios")]
use ios_keychain::KeyringStorage;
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
#[cfg(feature = "gui")]
mod gui;
#[cfg(feature = "gui")]
mod ipa;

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

/// The server iloader uses. It presents a Mac to Apple, as Sideloadly does.
const ANISETTE: &str = "https://mac-ani.jkcoxson.com";

fn anisette() -> Result<RemoteV3AnisetteProvider> {
    Ok(RemoteV3AnisetteProvider::default_provider()
        .map_err(|_| "anisette")?
        .set_url(ANISETTE)
        // A state provisioned with one server is not reused with another.
        .set_storage(Box::new(KeyringStorage::new("LunaStore.Anisette.Mac".into()))))
}

/// Keeps enough of a refused sign-in to diagnose it, so it is not retried blind.
#[cfg(not(feature = "mobile"))]
fn report_refusal(chain: &str, email: &str) {
    if let Some(number) = apple_number(chain) {
        send(json!({"apple_code":number}));
    }
    if let Some(data) = std::env::var_os("APPDATA") {
        let folder = PathBuf::from(data).join("LunaStore");
        let _ = std::fs::create_dir_all(&folder);
        let _ = std::fs::write(folder.join("connexion.log"), masked(chain, email));
    }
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
    assert_eq!(apple_number("index.crates.io-1949cf8c: Auth error -29004: mismatch"), Some(-29004));
    assert_eq!(apple_number("id 8f2a-1234-9c at 2026-12-27"), None);
    let chain = format!("user a@b.fr token {} end", "A1".repeat(20));
    assert_eq!(masked(&chain, "a@b.fr"), "user <email> token <masqué> end");
}

/// Apple's numeric reason, for example -29004.
fn apple_number(chain: &str) -> Option<i64> {
    chain.match_indices('-').find_map(|(at, _)| {
        // Dashes inside identifiers and paths are not error numbers.
        if chain[..at].ends_with(|c: char| c.is_ascii_alphanumeric()) {
            return None;
        }
        let rest = &chain[at + 1..];
        let end = rest.find(|c: char| !c.is_ascii_digit()).unwrap_or(rest.len());
        let whole = !rest[end..].starts_with(|c: char| c.is_ascii_alphanumeric());
        ((4..=6).contains(&end) && whole)
            .then(|| rest[..end].parse::<i64>().ok())
            .flatten()
            .map(|n| -n)
    })
}

/// The error chain without the address or anything long enough to be a token.
fn masked(chain: &str, email: &str) -> String {
    let token = |c: char| c.is_ascii_alphanumeric() || "+/=_".contains(c);
    chain
        .replace(email, "<email>")
        .split_inclusive(|c| !token(c))
        .map(|part| match part.find(|c| !token(c)) {
            Some(end) if end >= 32 => format!("<masqué>{}", &part[end..]),
            None if part.len() >= 32 => "<masqué>".into(),
            _ => part.into(),
        })
        .collect()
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
    let provider = anisette()?;
    let mut account = AppleAccountBuilder::new(&email)
        .err_429_retries(None)
        .anisette_provider(provider)
        .login(&pw, |params| async move { Ok(second_factor(params)) })
        .await
        .map_err(|e| {
            let chain = format!("{e:?}");
            #[cfg(not(feature = "mobile"))]
            report_refusal(&chain, &email);
            auth_code(&chain)
        })?;
    drop(pw);
    let (mut session, saved) = app_session(&mut account, &email).await?;
    let teams = session.list_teams().await.map_err(|_| "teams")?;
    if teams.is_empty() {
        return Err("teams");
    }
    if request["remember"] == true {
        let stored = session_store().store("apple", &saved);
        // On the PC a session that cannot be saved only means typing the password again.
        if cfg!(feature = "mobile") && stored.is_err() {
            return Err("session_save");
        }
    }
    Ok(Login {
        email,
        session,
        teams,
    })
}

// Only the app-scoped developer session is stored, never the password or a verification code.
fn session_store() -> KeyringStorage {
    KeyringStorage::new(if cfg!(target_os = "ios") {
        "LunaStore.iOS.DeveloperSession".into()
    } else {
        "LunaStore.Session".into()
    })
}

fn clear_session() -> Result<()> {
    // The mobile engine tests run on a PC and must not erase the companion's session.
    if cfg!(target_os = "ios") || cfg!(not(feature = "mobile")) {
        let store = session_store();
        if store
            .retrieve("apple")
            .map_err(|_| "session_save")?
            .is_some()
        {
            store.delete("apple").map_err(|_| "session_save")?;
        }
    }
    Ok(())
}

async fn app_session(
    account: &mut AppleAccount,
    email: &str,
) -> Result<(DeveloperSession, Zeroizing<String>)> {
    let token = account
        .get_app_token("xcode.auth")
        .await
        .map_err(|_| "session")?;
    let id = account
        .spd
        .as_ref()
        .and_then(|v| v.get("adsid"))
        .and_then(P::as_string)
        .ok_or("session")?
        .to_owned();
    let fields = (email, &id, &token.token, token.duration, token.expiry);
    let saved = Zeroizing::new(serde_json::to_string(&fields).map_err(|_| "session_save")?);
    let session = DeveloperSession::new(
        token,
        id,
        account.grandslam_client.clone(),
        account.anisette_generator.clone(),
    );
    Ok((session, saved))
}

async fn restore_session() -> Result<Login> {
    let saved = Zeroizing::new(
        session_store()
            .retrieve("apple")
            .map_err(|_| "session_save")?
            .ok_or("session")?,
    );
    let (email, id, token, duration, expiry): (String, String, String, u64, u64) =
        serde_json::from_str(&saved).map_err(|_| "session")?;
    let provider = anisette()?;
    let account = AppleAccountBuilder::new(&email)
        .err_429_retries(None)
        .anisette_provider(provider)
        .build()
        .await
        .map_err(|_| "session")?;
    let mut session = DeveloperSession::new(
        AppToken {
            token,
            duration,
            expiry,
        },
        id,
        account.grandslam_client,
        account.anisette_generator,
    );
    let teams = session.list_teams().await.map_err(|_| "session")?;
    if teams.is_empty() {
        return Err("teams");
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

/// LiveContainer runs apps inside itself. Without its shared group and keychain groups it opens
/// but launches nothing.
const LIVECONTAINER: &str = "com.kdt.livecontainer";

/// The first name LiveContainer looks for.
fn live_group(team: &str) -> String {
    format!("group.com.SideStore.SideStore.{team}")
}

/// Adds what LiveContainer's own entitlement files ask for, within what the profile grants.
fn live_entitlements(
    ent: &mut Dictionary,
    granted: &Dictionary,
    team: &str,
    shares_keychain: bool,
    keeps_own: bool,
) -> Result<()> {
    const GROUPS: &str = "com.apple.security.application-groups";
    let group = live_group(team);
    if !granted
        .get(GROUPS)
        .and_then(P::as_array)
        .is_some_and(|all| all.iter().any(|g| g.as_string() == Some(&group)))
    {
        return Err("appgroup");
    }
    ent.insert(GROUPS.into(), P::Array(vec![P::String(group)]));
    if shares_keychain {
        // One group per data container, 128 in all. The first is where the keychain writes.
        let base = format!("{team}.{LIVECONTAINER}.shared");
        let all = std::iter::once(base.clone()).chain((1..128).map(|n| format!("{base}.{n}")));
        // LunaStore's own group stays first, or it loses the session and key it already saved.
        let mut groups = match ent.remove("keychain-access-groups") {
            Some(P::Array(own)) if keeps_own => own,
            _ => Vec::new(),
        };
        groups.extend(all.map(P::String));
        ent.insert("keychain-access-groups".into(), P::Array(groups));
    }
    Ok(())
}

#[test]
fn livecontainer_entitlements() {
    let mut granted = Dictionary::new();
    let mut ent = Dictionary::new();
    assert_eq!(live_entitlements(&mut ent, &granted, "T", true, false), Err("appgroup"));
    granted.insert(
        "com.apple.security.application-groups".into(),
        P::Array(vec![P::String(live_group("T"))]),
    );
    live_entitlements(&mut ent, &granted, "T", false, false).unwrap();
    assert!(!ent.contains_key("keychain-access-groups"));
    ent.insert(
        "keychain-access-groups".into(),
        P::Array(vec![P::String("T.own".into())]),
    );
    let mut store = ent.clone();
    live_entitlements(&mut store, &granted, "T", true, true).unwrap();
    let keys = store["keychain-access-groups"].as_array().unwrap();
    assert_eq!((keys.len(), keys[0].as_string()), (129, Some("T.own")));
    live_entitlements(&mut ent, &granted, "T", true, false).unwrap();
    let keys = ent["keychain-access-groups"].as_array().unwrap();
    assert_eq!(keys.len(), 128);
    assert_eq!(keys[0].as_string(), Some("T.com.kdt.livecontainer.shared"));
    assert_eq!(keys[127].as_string(), Some("T.com.kdt.livecontainer.shared.127"));
}

/// On the phone, keeps Apple's own words: "install" alone does not say whether the app limit, the
/// profile or the connection is at fault.
fn detail(stage: &'static str, error: impl std::fmt::Display) -> &'static str {
    #[cfg(feature = "mobile")]
    {
        let text = error.to_string();
        let line = text
            .lines()
            .map(|l| l.trim_start_matches(['\u{25cf}', ' ']))
            .find(|l| !l.is_empty())
            .unwrap_or("");
        direct::note(&format!("{stage}: {line}"));
        let short: String = line.chars().take(300).collect();
        // shortcut: leaks a few hundred bytes per failure so the engine's error stays &'static str.
        Box::leak(format!("{stage}:{short}").into_boxed_str())
    }
    #[cfg(not(feature = "mobile"))]
    {
        let _ = error;
        stage
    }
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
    let mut targets: Vec<String> =
        serde_json::from_value(request["targets"].clone()).map_err(|_| "input")?;
    let prefix = format!("ls.{}.", team.team_id.to_lowercase());
    #[cfg(feature = "mobile")]
    let own = request["selfRenewal"] == true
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
    // Only LiveContainer, or LunaStore with LiveContainer inside: the shared group holds the
    // signing key, so no other IPA may ask for it by carrying the same framework.
    let store = own || primary == format!("{prefix}app.lunastore.lunastore");
    let live = primary == format!("{prefix}{LIVECONTAINER}")
        || (store && path.join("Frameworks/LiveContainerShared.framework").is_dir());
    let mut registered = app
        .register_app_ids(&ExtensionsBehavior::RegisterAll, session, team)
        .await;
    // Apple's own words, or a spent quota cannot be told from another refusal.
    #[cfg(not(feature = "mobile"))]
    if let Err(e) = &registered {
        report_refusal(&format!("appids: {e}"), &account.email);
    }
    // A free account registers about ten App IDs a week, and LunaStore with LiveContainer asks for
    // four. Refused, it goes without its three extensions; a later renewal brings them back.
    let mut trimmed = false;
    if store && live && targets.len() > 1 {
        if let Err(e) = &registered {
            let _ = detail("appids", e);
            std::fs::remove_dir_all(path.join("PlugIns")).map_err(|_| "bundle")?;
            targets.truncate(1);
            trimmed = true;
            registered = Application::new(path.clone())
                .map_err(|_| "bundle")?
                .register_app_ids(&ExtensionsBehavior::RegisterAll, session, team)
                .await;
        }
    }
    let ids = registered.map_err(|e| detail("appids", e))?;
    if live {
        let group = session
            .ensure_app_group(team, "LiveContainer", &live_group(&team.team_id), None)
            .await
            .map_err(|e| detail("appgroup", e))?;
        // Before the profiles are downloaded: they carry the groups.
        for target in &targets {
            let mut id = ids
                .iter()
                .find(|entry| &entry.identifier == target)
                .ok_or("appids")?
                .clone();
            id.ensure_group_feature(session, team)
                .await
                .map_err(|e| detail("appgroup", e))?;
            session
                .assign_app_group(team, &group, &id, None)
                .await
                .map_err(|e| detail("appgroup", e))?;
        }
    }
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
        let (mut ent, record) =
            validate_profile(&profile, &team.team_id, target, device, &cert)?;
        if live {
            live_entitlements(
                &mut ent,
                &profile.entitlements(),
                &team.team_id,
                target == &primary || target.ends_with(".LiveProcess"),
                store && target == &primary,
            )?;
        }
        profiles.push((target, ent, data, profile));
        receipt.push(record);
    }
    send(json!({"stage":"sign"}));
    #[cfg(not(feature = "mobile"))]
    let shared = identity.private_key.clone();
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
    let mut proxy = match &mut link {
        Link::Direct(provider) => {
            isideload::sideload::install::install_app(provider, &path, |_| {})
                .await
                .map_err(|e| detail("install", e))?;
            InstallationProxyClient::connect(provider)
                .await
                .map_err(|e| detail("lookup", e))?
        }
        Link::Tunnel(link, services) => {
            isideload::sideload::install::install_app_rsd(link, services, &path, |_| {})
                .await
                .map_err(|e| detail("install", e))?;
            InstallationProxyClient::connect_rsd(link, services)
                .await
                .map_err(|e| detail("lookup", e))?
        }
    };
    #[cfg(not(feature = "mobile"))]
    let mut proxy = {
        // Opt-in: the Python companion does not expect progress messages.
        let progress = request["progress"] == true;
        install_app(&provider, &path, |percent| {
            if progress {
                send(json!({"progress":percent}));
            }
        })
            .await
            .map_err(|_| "install")?;
        InstallationProxyClient::connect(&provider)
            .await
            .map_err(|_| "lookup")?
    };
    let apps = proxy
        .get_apps(None, Some(vec![primary.clone()]))
        .await
        .map_err(|e| detail("lookup", e))?;
    let found = apps
        .get(&primary)
        .and_then(P::as_dictionary)
        .and_then(|p| p.get("CFBundleVersion"))
        .and_then(P::as_string);
    if found != Some(build.as_str()) {
        let text = found.map_or("the app is not on the iPhone".into(), |v| {
            format!("the iPhone has build {v}, expected {build}")
        });
        return Err(detail("lookup", text));
    }
    #[cfg(not(feature = "mobile"))]
    if primary == format!("{prefix}app.lunastore.lunastore") {
        identity::share(&provider, &primary, &shared).await?;
    }
    Ok(json!({"team":team.team_id,"profiles":receipt,"noExtensions":trimmed}))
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
    // The record Apple's software already holds for this trusted computer, for the VPN-free way.
    let mut record = idevice::usbmuxd::UsbmuxdConnection::default()
        .await
        .map_err(|_| "usb")?
        .get_pair_record(id)
        .await
        .map_err(|_| "trust")?;
    enable_wireless(&provider).await;
    record.udid = Some(id.to_owned());
    let classic = Zeroizing::new(record.serialize().map_err(|_| "trust")?);
    let mut f = container
        .open("tmp/LunaClassic.plist", AfcFopenMode::WrOnly)
        .await
        .map_err(|_| "container")?;
    f.write_entire(&classic).await.map_err(|_| "container")?;
    f.close().await.map_err(|_| "container")?;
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

/// Lets lockdownd accept connections that do not come from the cable. Best effort: the phone says
/// so when it still refuses.
#[cfg(not(feature = "mobile"))]
async fn enable_wireless(provider: &UsbmuxdProvider) {
    use idevice::{lockdown::LockdownClient, provider::IdeviceProvider as _};
    let Ok(mut lockdown) = LockdownClient::connect(provider).await else {
        return;
    };
    let Ok(pairing) = provider.get_pairing_file().await else {
        return;
    };
    if lockdown.start_session(&pairing).await.is_err() {
        return;
    }
    for key in ["EnableWifiDebugging", "EnableWifiConnections"] {
        let _ = lockdown
            .set_value(key, true.into(), Some("com.apple.mobile.wireless_lockdown"))
            .await;
    }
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
        "phones" => {
            let mut list = Vec::new();
            for d in devices().await? {
                let name = connected(&d.udid).await.ok().map(|(_, info)| info.name);
                list.push(json!({"id":d.udid,"name":name}));
            }
            Ok(json!(list))
        }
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
            let account = if req["op"] == "resume" {
                restore_session().await?
            } else {
                clear_session()?;
                login(&mut req).await?
            };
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
        #[cfg(feature = "mobile")]
        "apps" | "uninstall" => manage(&req).await,
        "status" | "install" | "certificates" | "revoke" | "export" | "appids" | "delete_appid" => {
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
            #[cfg(feature = "mobile")]
            if req["op"] == "revoke" {
                login
                    .session
                    .revoke_development_cert(&team, field(&req, "serial")?, None)
                    .await
                    .map_err(|e| detail("revoke", e))?;
                return Ok(json!(true));
            }
            #[cfg(feature = "mobile")]
            if req["op"] == "appids" {
                let list = login
                    .session
                    .list_app_ids(&team, None)
                    .await
                    .map_err(|e| detail("appids", e))?;
                let entries: Vec<_> = list
                    .app_ids
                    .into_iter()
                    .map(|a| {
                        let expiry = a
                            .expiration_date
                            .and_then(|d| SystemTime::from(d).duration_since(UNIX_EPOCH).ok())
                            .map(|d| d.as_secs());
                        json!({"id":a.app_id_id,"identifier":a.identifier,"name":a.name,"expiry":expiry})
                    })
                    .collect();
                return Ok(json!({"entries":entries,"available":list.available_quantity}));
            }
            #[cfg(feature = "mobile")]
            if req["op"] == "delete_appid" {
                login
                    .session
                    .delete_app_id(&team, field(&req, "id")?, None)
                    .await
                    .map_err(|e| detail("appid_delete", e))?;
                return Ok(json!(true));
            }
            // For LiveContainer, which signs the apps inside it. Only on the phone: the key
            // never leaves it through the PC window.
            #[cfg(feature = "mobile")]
            if req["op"] == "export" {
                use base64::Engine;
                use rand::RngCore;
                let identity =
                    identity::resolve(&mut login.session, &team, &login.email).await?;
                let mut secret = [0u8; 16];
                rand::rngs::OsRng.fill_bytes(&mut secret);
                let password: String = secret.iter().map(|b| format!("{b:02x}")).collect();
                let p12 = identity.as_p12(&password).await.map_err(|_| "cert_export")?;
                return Ok(json!({
                    "p12": base64::engine::general_purpose::STANDARD.encode(p12),
                    "password": password,
                }));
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
fn main() {
    // The window runs this same program with --worker, which keeps the signing engine isolated.
    #[cfg(feature = "gui")]
    if std::env::args().nth(1).as_deref() != Some("--worker") {
        return gui::run();
    }
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .expect("runtime")
        .block_on(serve());
}

#[cfg(not(feature = "mobile"))]
async fn serve() {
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
#[tokio::test]
#[ignore = "Contacts Apple and the Anisette server, without any account"]
async fn anisette_server_provisions() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let mut account = AppleAccountBuilder::new("nobody@example.invalid")
        .anisette_provider(anisette().unwrap())
        .build()
        .await
        .unwrap();
    account
        .anisette_generator
        .get_anisette_data(account.grandslam_client.clone())
        .await
        .unwrap();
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
