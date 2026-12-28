//! The iPhone reaching its own lockdownd without a VPN (iOS 26.4 and later): an IPv4-mapped
//! destination on a dual-stack socket pinned to the loopback interface. Needs Wi-Fi or Personal
//! Hotspot. Technique published at github.com/zhosix/ldprobe.

use idevice::{Idevice, IdeviceError, pairing_file::PairingFile, provider::IdeviceProvider};
use socket2::{Domain, Protocol, SockAddr, Socket, Type};
use std::{
    future::Future,
    io,
    net::{Ipv4Addr, SocketAddrV6},
    pin::Pin,
    time::Duration,
};

/// The two ways of addressing ourselves: our own address, or "any" from our own address.
fn attempts(host: Ipv4Addr, port: u16) -> [(SocketAddrV6, Option<SocketAddrV6>); 2] {
    let at = |ip: Ipv4Addr, port| SocketAddrV6::new(ip.to_ipv6_mapped(), port, 0, 0);
    [
        (at(host, port), None),
        (at(Ipv4Addr::UNSPECIFIED, port), Some(at(host, 0))),
    ]
}

/// A usable local address: the packets never leave the phone, but they need a real interface.
pub fn usable(host: &str) -> Option<Ipv4Addr> {
    host.parse::<Ipv4Addr>()
        .ok()
        .filter(|ip| !ip.is_loopback() && !ip.is_unspecified() && !ip.is_multicast() && !ip.is_broadcast())
}

fn open(target: SocketAddrV6, source: Option<SocketAddrV6>) -> io::Result<std::net::TcpStream> {
    let socket = Socket::new(Domain::IPV6, Type::STREAM, Some(Protocol::TCP))?;
    socket.set_only_v6(false)?;
    #[cfg(target_vendor = "apple")]
    {
        // SAFETY: a constant, NUL-terminated interface name.
        let loopback = unsafe { libc::if_nametoindex(c"lo0".as_ptr()) };
        socket.bind_device_by_index_v6(std::num::NonZeroU32::new(loopback))?;
    }
    if let Some(source) = source {
        socket.bind(&SockAddr::from(source))?;
    }
    socket.connect_timeout(&SockAddr::from(target), Duration::from_millis(1500))?;
    socket.set_nonblocking(true)?;
    Ok(socket.into())
}

#[derive(Debug, Clone)]
pub struct Direct {
    pub host: Ipv4Addr,
    pub pairing: Vec<u8>,
}

impl IdeviceProvider for Direct {
    fn connect(
        &self,
        port: u16,
    ) -> Pin<Box<dyn Future<Output = Result<Idevice, IdeviceError>> + Send>> {
        let host = self.host;
        Box::pin(async move {
            let [first, second] = attempts(host, port);
            let stream = open(first.0, first.1).or_else(|_| open(second.0, second.1))?;
            let stream = tokio::net::TcpStream::from_std(stream)?;
            Ok(Idevice::new(Box::new(stream), "LunaStore"))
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
fn addresses_itself_two_ways_and_refuses_unusable_hosts() {
    let [(direct, none), (any, source)] = attempts(Ipv4Addr::new(192, 168, 1, 20), 62078);
    assert_eq!(direct.to_string(), "[::ffff:192.168.1.20]:62078");
    assert!(none.is_none());
    assert_eq!(any.to_string(), "[::ffff:0.0.0.0]:62078");
    assert_eq!(source.unwrap().to_string(), "[::ffff:192.168.1.20]:0");
    assert!(usable("172.20.10.1").is_some());
    assert!(usable("127.0.0.1").is_none() && usable("0.0.0.0").is_none() && usable("x").is_none());
}
