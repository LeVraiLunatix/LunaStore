#![cfg(feature = "mobile")]
#![allow(unused_imports)]
include!("main.rs");

mod direct;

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
use std::{
    ffi::{CStr, CString, c_char},
    sync::{Mutex, OnceLock, mpsc},
};
use tokio::net::TcpStream;

enum Link {
    Direct(direct::Direct),
    Tunnel(AdapterHandle, RsdHandshake),
}

/// Without a VPN when possible, through LocalDevVPN when nothing else opens.
async fn local_link(req: &Value) -> Result<(Link, IdeviceInfo)> {
    direct::new_trace();
    let classic = match req["classic"].as_str() {
        Some(text) => Some(Zeroizing::new(
            base64::engine::general_purpose::STANDARD
                .decode(text)
                .map_err(|_| "pair")?,
        )),
        None => None,
    };
    let hosts: Vec<_> = req["hosts"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .filter_map(direct::usable)
        .take(3)
        .collect();
    if hosts.is_empty() {
        direct::note("no Wi-Fi or hotspot address");
    }
    if let Some(pairing) = &classic {
        if let Some(found) = direct_link(&hosts, pairing).await {
            return Ok(found);
        }
    }
    // The same trick for remote pairing: everything then travels inside one tunnel, so it does
    // not matter which ports iOS opens for its services.
    for host in hosts {
        direct::note(&format!("tunnel to {host}"));
        match tokio::time::timeout(Duration::from_secs(8), tunnel_link(req, Some(host))).await {
            Ok(Ok(found)) => {
                direct::note("tunnel: ok");
                return Ok(found);
            }
            Ok(Err(stage)) => direct::note(&format!("tunnel: stopped at {stage}")),
            Err(_) => direct::note("tunnel: no answer"),
        }
    }
    direct::note("LocalDevVPN");
    tokio::time::timeout(Duration::from_secs(10), tunnel_link(req, None))
        .await
        .unwrap_or(Err("vpn"))
        .map_err(|e| if classic.is_some() && e == "vpn" { "direct" } else { e })
}

async fn direct_link(hosts: &[std::net::Ipv4Addr], pairing: &[u8]) -> Option<(Link, IdeviceInfo)> {
    for &host in hosts {
        direct::note(&format!("lockdown to {host}"));
        let mut provider = direct::Direct { host, pairing: pairing.to_vec(), beat: None };
        let opened = async {
            let info = IdeviceInfo::from_device(&provider)
                .await
                .map_err(|e| format!("{e:?}"))?;
            match direct::beat(&provider).await {
                Ok(beat) => {
                    provider.beat = Some(std::sync::Arc::new(beat));
                    direct::note("heartbeat: ok");
                }
                Err(error) => direct::note(&format!("heartbeat: {error:?}")),
            }
            // Answering is not enough: a list must come back, or nothing can be done here.
            InstallationProxyClient::connect(&provider)
                .await
                .map_err(|e| format!("service: {e:?}"))?
                .get_apps(Some("User"), None)
                .await
                .map_err(|e| format!("listing: {e:?}"))?;
            Ok::<_, String>(info)
        };
        let outcome = tokio::time::timeout(Duration::from_secs(20), opened).await;
        match outcome {
            Ok(Ok(info)) => {
                direct::note("lockdown: ok, apps listed");
                return Some((Link::Direct(provider), info));
            }
            Ok(Err(error)) => direct::note(&format!("lockdown: {error}")),
            Err(_) => direct::note("lockdown: no answer"),
        }
    }
    None
}

/// Apps put on this iPhone with a development certificate, by any tool. App Store and TestFlight
/// apps are signed by Apple and never appear: they are the only ones LunaStore may not remove.
fn sideloaded<'a>(apps: impl IntoIterator<Item = (&'a String, &'a plist::Value)>) -> Vec<Value> {
    let mut found: Vec<Value> = apps
        .into_iter()
        .filter_map(|(bundle, app)| {
            let app = app.as_dictionary()?;
            let text = |key: &str| app.get(key).and_then(plist::Value::as_string);
            let signer = text("SignerIdentity")?;
            if !signer.starts_with("Apple Development") && !signer.starts_with("iPhone Developer") {
                return None;
            }
            Some(json!({
                "bundle": bundle,
                "name": text("CFBundleDisplayName").or(text("CFBundleName")).unwrap_or(bundle),
                "version": text("CFBundleShortVersionString").unwrap_or(""),
            }))
        })
        .collect();
    found.sort_by_key(|a| a["name"].as_str().unwrap_or("").to_lowercase());
    found
}

/// Lists or removes sideloaded apps: what frees one of the three places of a free account.
async fn manage(req: &Value) -> Result<Value> {
    let (mut link, info) = local_link(req).await?;
    if !info.udid.eq_ignore_ascii_case(field(req, "device")?) {
        return Err("device");
    }
    let mut proxy = match &mut link {
        Link::Direct(provider) => InstallationProxyClient::connect(provider).await,
        Link::Tunnel(link, services) => InstallationProxyClient::connect_rsd(link, services).await,
    }
    .map_err(|e| detail("apps", format!("{e:?}")))?;
    direct::note("apps: service open");
    let apps = sideloaded(
        &proxy
            .get_apps(Some("User"), None)
            .await
            .map_err(|e| detail("apps", format!("{e:?}")))?,
    );
    if req["op"] == "apps" {
        return Ok(json!(apps));
    }
    let bundle = field(req, "bundle")?;
    if bundle == field(req, "own")? || !apps.iter().any(|a| a["bundle"] == bundle) {
        return Err("protected");
    }
    proxy
        .uninstall(bundle, None)
        .await
        .map_err(|e| detail("uninstall", format!("{e:?}")))?;
    Ok(json!(true))
}

#[test]
fn only_development_signed_apps_can_be_listed_or_removed() {
    let app = |signer: &str| {
        let mut d = plist::Dictionary::new();
        d.insert("SignerIdentity".into(), signer.into());
        d.insert("CFBundleName".into(), "Name".into());
        plist::Value::Dictionary(d)
    };
    let apps = std::collections::HashMap::from([
        ("ls.team.app".to_string(), app("Apple Development: someone (ABC)")),
        ("com.other.app".to_string(), app("iPhone Developer: someone (ABC)")),
        ("com.store.app".to_string(), app("Apple iPhone OS Application Signing")),
        ("com.beta.app".to_string(), app("TestFlight Beta Distribution")),
        ("com.unsigned.app".to_string(), plist::Value::Dictionary(plist::Dictionary::new())),
    ]);
    let mut listed: Vec<String> = sideloaded(&apps)
        .iter()
        .map(|a| a["bundle"].as_str().unwrap().to_owned())
        .collect();
    listed.sort();
    assert_eq!(listed, ["com.other.app", "ls.team.app"]);
}

/// Remote pairing tunnel, to our own address (`Some`) or to the address LocalDevVPN gives (`None`).
async fn tunnel_link(req: &Value, own: Option<std::net::Ipv4Addr>) -> Result<(Link, IdeviceInfo)> {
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
    let open = |port: u16| async move {
        match own {
            Some(host) => direct::stream(host, port),
            None => TcpStream::connect(("10.7.0.1", port)).await,
        }
    };
    let socket = open(port).await.map_err(|_| "vpn")?;
    let mut peer = RemotePairingClient::new(RpPairingSocket::new(socket), "LunaStore");
    peer.attempt_pair_verify().await.map_err(|_| "vpn")?;
    peer.validate_pairing(&mut keys).await.map_err(|_| "pair")?;
    let tunnel_port = peer.create_tcp_listener().await.map_err(|_| "tunnel")?;
    let stream = open(tunnel_port).await.map_err(|_| "tunnel")?;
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
    let version = lock
        .get_value(Some("ProductVersion"), None)
        .await
        .map_err(|_| "device")?
        .as_string()
        .ok_or("device")?
        .to_owned();
    Ok((
        Link::Tunnel(link, services),
        IdeviceInfo::new("LunaStore iPhone".into(), udid, version),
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
                _ => 90,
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
