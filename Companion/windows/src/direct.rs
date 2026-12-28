//! The iPhone reaching its own lockdownd without a VPN (iOS 26.4 and later): an IPv4-mapped
//! destination on a dual-stack socket pinned to the loopback interface. Needs Wi-Fi or Personal
//! Hotspot. Technique published at github.com/zhosix/ldprobe.

use idevice::{
    Idevice, IdeviceError, IdeviceService, heartbeat::HeartbeatClient, pairing_file::PairingFile,
    provider::IdeviceProvider,
};
use socket2::{Domain, Protocol, SockAddr, Socket, Type};
use std::{
    future::Future,
    io,
    net::{Ipv4Addr, SocketAddrV6},
    pin::Pin,
    sync::Arc,
    time::Duration,
};

/// Ways of addressing ourselves. The first two are the published ones; the others are there
/// because the ports iOS opens for its services may not listen the same way.
fn attempts(host: Ipv4Addr, port: u16) -> [(SocketAddrV6, Option<SocketAddrV6>, bool); 5] {
    let at = |ip: Ipv4Addr, port| SocketAddrV6::new(ip.to_ipv6_mapped(), port, 0, 0);
    [
        (at(host, port), None, true),
        (at(Ipv4Addr::UNSPECIFIED, port), Some(at(host, 0)), true),
        (at(host, port), None, false),
        (at(host, port), Some(at(host, 0)), true),
        (at(Ipv4Addr::LOCALHOST, port), None, true),
    ]
}

fn trace_path() -> std::path::PathBuf {
    std::env::temp_dir().join("LunaDirect.txt")
}

pub fn new_trace() {
    let _ = std::fs::remove_file(trace_path());
}

/// Kept in the app's container so a failure can be read over USB. Never any key in it.
pub fn note(line: &str) {
    use io::Write;
    if let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(trace_path()) {
        let _ = writeln!(file, "{line}");
    }
}

/// A usable local address: the packets never leave the phone, but they need a real interface.
pub fn usable(host: &str) -> Option<Ipv4Addr> {
    host.parse::<Ipv4Addr>()
        .ok()
        .filter(|ip| !ip.is_loopback() && !ip.is_unspecified() && !ip.is_multicast() && !ip.is_broadcast())
}

fn open(
    target: SocketAddrV6,
    source: Option<SocketAddrV6>,
    loopback: bool,
) -> io::Result<std::net::TcpStream> {
    let socket = Socket::new(Domain::IPV6, Type::STREAM, Some(Protocol::TCP))?;
    socket.set_only_v6(false)?;
    #[cfg(target_vendor = "apple")]
    if loopback {
        // SAFETY: a constant, NUL-terminated interface name.
        let index = unsafe { libc::if_nametoindex(c"lo0".as_ptr()) };
        socket.bind_device_by_index_v6(std::num::NonZeroU32::new(index))?;
    }
    #[cfg(not(target_vendor = "apple"))]
    let _ = loopback;
    if let Some(source) = source {
        socket.bind(&SockAddr::from(source))?;
    }
    socket.connect_timeout(&SockAddr::from(target), Duration::from_millis(1500))?;
    socket.set_nonblocking(true)?;
    Ok(socket.into())
}

/// A connection from this iPhone to itself, by the first way that answers.
pub fn stream(host: Ipv4Addr, port: u16) -> io::Result<tokio::net::TcpStream> {
    let mut last = io::Error::from(io::ErrorKind::NotConnected);
    for (way, (target, source, loopback)) in attempts(host, port).into_iter().enumerate() {
        match open(target, source, loopback) {
            Ok(stream) => {
                note(&format!("  port {port} way {way}: connected"));
                return tokio::net::TcpStream::from_std(stream);
            }
            Err(error) => {
                note(&format!("  port {port} way {way}: {error:?}"));
                last = error;
            }
        }
    }
    Err(last)
}

#[derive(Debug, Clone)]
pub struct Direct {
    pub host: Ipv4Addr,
    pub pairing: Vec<u8>,
    pub beat: Option<Arc<Beat>>,
}

/// iOS closes the service connections of a network link unless its heartbeat is answered.
#[derive(Debug)]
pub struct Beat(tokio::task::JoinHandle<()>);

impl Drop for Beat {
    fn drop(&mut self) {
        self.0.abort();
    }
}

pub async fn beat(provider: &Direct) -> Result<Beat, IdeviceError> {
    let mut client = HeartbeatClient::connect(provider).await?;
    let mut wait = client.get_marco(8).await?;
    client.send_polo().await?;
    Ok(Beat(tokio::spawn(async move {
        loop {
            match client.get_marco(wait + 5).await {
                Ok(next) => wait = next,
                Err(error) => return note(&format!("heartbeat: {error:?}")),
            }
            if let Err(error) = client.send_polo().await {
                return note(&format!("heartbeat: {error:?}"));
            }
        }
    })))
}

impl IdeviceProvider for Direct {
    fn connect(
        &self,
        port: u16,
    ) -> Pin<Box<dyn Future<Output = Result<Idevice, IdeviceError>> + Send>> {
        let host = self.host;
        Box::pin(async move {
            Ok(Idevice::new(Box::new(stream(host, port)?), "LunaStore"))
        })
    }

    fn label(&self) -> &str {
        "LunaStore"
    }

    fn get_pairing_file(
        &self,
    ) -> Pin<Box<dyn Future<Output = Result<PairingFile, IdeviceError>> + Send>> {
        let bytes = self.pairing.clone();
        Box::pin(async move { PairingFile::from_bytes(&bytes) })
    }
}

#[test]
fn addresses_itself_several_ways_and_refuses_unusable_hosts() {
    let ways = attempts(Ipv4Addr::new(192, 168, 1, 20), 62078);
    assert_eq!(ways[0].0.to_string(), "[::ffff:192.168.1.20]:62078");
    assert!(ways[0].1.is_none() && ways[0].2);
    assert_eq!(ways[1].0.to_string(), "[::ffff:0.0.0.0]:62078");
    assert_eq!(ways[1].1.unwrap().to_string(), "[::ffff:192.168.1.20]:0");
    assert!(usable("172.20.10.1").is_some());
    assert!(usable("127.0.0.1").is_none() && usable("0.0.0.0").is_none() && usable("x").is_none());
}
