#![cfg(feature = "mobile")]
#![allow(unused_imports)]
include!("main.rs");

use base64::Engine as _;
use idevice::{
    RsdService,
    lockdown::LockdownClient,
    remote_pairing::{
        RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native,
    },
    rsd::RsdHandshake,
    tcp::handle::AdapterHandle,
};
use isideload::{
    auth::apple_account::{AppToken, AppleAccount},
    util::storage::SideloadingStorage,
};
use std::{
    ffi::{CStr, CString, c_char},
    sync::{Mutex, OnceLock, mpsc},
};
use tokio::net::TcpStream;

// Only the app-scoped developer session lives in the iPhone Keychain.
// The password, verification codes and session data never cross to the PC.
fn session_store() -> KeyringStorage {
    KeyringStorage::new("LunaStore.iOS.DeveloperSession".into())
}

fn clear_session() -> Result<()> {
    #[cfg(target_os = "ios")]
    {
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

async fn phone_session(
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
    let provider = RemoteV3AnisetteProvider::default()
        .map_err(|_| "anisette")?
        .set_storage(Box::new(KeyringStorage::new("LunaStore.Anisette".into())));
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

// Restrict all developer connections to the local VPN's device endpoint.
async fn local_link(req: &Value) -> Result<((AdapterHandle, RsdHandshake), IdeviceInfo)> {
    let raw = Zeroizing::new(
        base64::engine::general_purpose::STANDARD
            .decode(field(req, "pair")?)
            .map_err(|_| "pair")?,
    );
    let mut keys = RpPairingFile::from_bytes(&raw).map_err(|_| "pair")?;
    if keys.e_private_key.verifying_key() != keys.e_public_key {
        return Err("pair");
    }
    let port = field(req, "port")?.parse::<u16>().map_err(|_| "port")?;
    if port < 1024 {
        return Err("port");
    }
    let host = "10.7.0.1";
    let socket = TcpStream::connect((host, port)).await.map_err(|_| "vpn")?;
    let mut peer = RemotePairingClient::new(RpPairingSocket::new(socket), "LunaStore");
    peer.attempt_pair_verify().await.map_err(|_| "vpn")?;
    peer.validate_pairing(&mut keys).await.map_err(|_| "pair")?;
    let tunnel_port = peer.create_tcp_listener().await.map_err(|_| "tunnel")?;
    let stream = TcpStream::connect((host, tunnel_port))
        .await
        .map_err(|_| "tunnel")?;
    let tunnel = connect_tls_psk_tunnel_native(stream, peer.encryption_key())
        .await
        .map_err(|_| "tunnel")?;
    let client = tunnel.info.client_address.parse().map_err(|_| "tunnel")?;
    let server = tunnel.info.server_address.parse().map_err(|_| "tunnel")?;
    let mss = (tunnel.info.mtu as usize).clamp(1280, 8192) - 60;
    let port = tunnel.info.server_rsd_port;
    let mut adapter =
        idevice::tcp::adapter::Adapter::new(Box::new(tunnel.into_inner()), client, server);
    adapter.set_mss(mss);
    let mut link = adapter.to_async_handle();
    let socket = link.connect(port).await.map_err(|_| "rsd")?;
    let mut services = RsdHandshake::new(socket).await.map_err(|_| "rsd")?;
    let mut lock = LockdownClient::connect_rsd(&mut link, &mut services)
        .await
        .map_err(|_| "rsd")?;
    let udid = lock
        .get_value(Some("UniqueDeviceID"), None)
        .await
        .map_err(|_| "device")?
        .as_string()
        .ok_or("device")?
        .to_owned();
    if !(20..=50).contains(&udid.len()) || !udid.bytes().all(|c| c == b'-' || c.is_ascii_hexdigit())
    {
        return Err("device");
    }
    Ok((
        (link, services),
        IdeviceInfo::new("LunaStore iPhone".into(), udid),
    ))
}

// Single, private in-process request channel. No listening socket, subprocess or on-disk queue.
struct Ports {
    tx: mpsc::Sender<Value>,
    rx: mpsc::Receiver<Value>,
}
static SERVICE: OnceLock<Mutex<Ports>> = OnceLock::new();
static EVENTS: OnceLock<mpsc::Sender<Value>> = OnceLock::new();
static ANSWERS: OnceLock<Mutex<mpsc::Receiver<Value>>> = OnceLock::new();

fn send(v: Value) {
    if let Some(tx) = EVENTS.get() {
        let _ = tx.send(v);
    }
}
fn receive() -> Option<Value> {
    ANSWERS.get()?.lock().ok()?.recv().ok()
}
fn start() -> Mutex<Ports> {
    let (tx, requests) = mpsc::channel::<Value>();
    let (events, rx) = mpsc::channel();
    let _ = EVENTS.set(events);
    let _ = ANSWERS.set(Mutex::new(requests));
    std::thread::spawn(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let mut state = None;
        loop {
            let Ok(mut request) = ANSWERS.get().unwrap().lock().unwrap().recv() else {
                break;
            };
            let limit = match request["op"].as_str() {
                Some("install") => 820,
                Some("login") => 300,
                _ => 40,
            };
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                runtime.block_on(async {
                    tokio::time::timeout(
                        Duration::from_secs(limit),
                        handle(request.take(), &mut state),
                    )
                    .await
                })
            }));
            send(match result {
                Ok(Ok(Ok(value))) => json!({"ok":value}),
                Ok(Ok(Err(e))) => json!({"error":e}),
                Ok(Err(_)) => json!({"error":"timeout"}),
                Err(_) => {
                    state = None;
                    json!({"error":"engine"})
                }
            });
        }
    });
    Mutex::new(Ports { tx, rx })
}

fn exchange(input: &str) -> Result<Value> {
    let req: Value = serde_json::from_str(input).map_err(|_| "input")?;
    let ports = SERVICE.get_or_init(start).lock().map_err(|_| "engine")?;
    if req["op"] != "next" {
        ports.tx.send(req).map_err(|_| "engine")?;
    }
    ports
        .rx
        .recv_timeout(Duration::from_secs(900))
        .map_err(|_| "timeout")
}

/// # Safety
/// Caller provides a NUL-terminated UTF-8 string for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_request(input: *const c_char) -> *mut c_char {
    if input.is_null() {
        return std::ptr::null_mut();
    }
    let result = std::panic::catch_unwind(|| {
        let text = unsafe { CStr::from_ptr(input) }
            .to_str()
            .map_err(|_| "input")?;
        exchange(text)
    })
    .unwrap_or(Err("engine"))
    .unwrap_or_else(|e| json!({"error":e}));
    CString::new(result.to_string()).unwrap().into_raw()
}

/// # Safety
/// Argument must be a live pointer returned by luna_request. Call once only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_release(p: *mut c_char) {
    if !p.is_null() {
        drop(unsafe { CString::from_raw(p) })
    }
}

#[test]
fn rejects_missing_pairing_without_network() {
    assert_eq!(
        exchange(r#"{"op":"local","pair":"AA==","port":"49152"}"#).unwrap()["error"],
        "pair"
    );
    assert_eq!(exchange(r#"{"op":"logout"}"#).unwrap()["ok"], true);
}
