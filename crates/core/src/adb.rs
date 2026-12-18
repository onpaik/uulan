//! ADB server forwarding for one remote desktop session. Only setup goes over the control
//! connection. Each ADB client gets a separate, backpressured, full-duplex TCP stream.

use crate::net::{read_msg, write_msg, Event, SessionInfo};
use crate::proto::{ADB_HELLO, T_ADB_OPEN, T_ADB_START};
use std::collections::HashMap;
use std::io;
use std::net::{Ipv4Addr, Shutdown, SocketAddr, TcpStream};
use std::sync::{mpsc::Sender, Arc, Mutex, Weak};
use std::thread;
use std::time::Duration;

pub const HOST_PORT: u16 = 15037;
const SERVER_PORT: u16 = 5037;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
const MAX_CONNECTIONS: usize = 16;
pub type Ticket = [u8; 16];

type Sockets = Mutex<HashMap<Ticket, Option<(TcpStream, TcpStream)>>>;

/// Owned by the control session, never by a worker. Count pending connections too.
#[derive(Default)]
pub struct Tunnels(Arc<Sockets>);

pub struct Slot {
    sockets: Weak<Sockets>,
    ticket: Ticket,
}

impl Tunnels {
    pub fn reserve(&self, ticket: Ticket) -> Option<Slot> {
        let mut sockets = self.0.lock().unwrap();
        if sockets.len() >= MAX_CONNECTIONS || sockets.contains_key(&ticket) {
            return None;
        }
        sockets.insert(ticket, None);
        Some(Slot { sockets: Arc::downgrade(&self.0), ticket })
    }
}

impl Drop for Tunnels {
    fn drop(&mut self) {
        for (a, b) in self.0.lock().unwrap().drain().filter_map(|(_, pair)| pair) {
            let _ = a.shutdown(Shutdown::Both);
            let _ = b.shutdown(Shutdown::Both);
        }
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        if let Some(sockets) = self.sockets.upgrade() {
            sockets.lock().unwrap().remove(&self.ticket);
        }
    }
}

impl Slot {
    pub fn bridge(self, local: TcpStream, wire: TcpStream) -> io::Result<()> {
        local.set_nodelay(true)?;
        wire.set_nodelay(true)?;
        {
            let Some(sockets) = self.sockets.upgrade() else { return Ok(()) };
            let mut sockets = sockets.lock().unwrap();
            let Some(slot) = sockets.get_mut(&self.ticket) else { return Ok(()) };
            *slot = Some((local.try_clone()?, wire.try_clone()?));
        }
        thread::scope(|scope| {
            thread::Builder::new().name("adb-upload".into()).spawn_scoped(scope, || pump(&local, &wire))?;
            pump(&wire, &local);
            Ok(())
        })
    }
}

// A clean EOF only closes one direction. ADB can still have a response to deliver.
fn pump(mut from: &TcpStream, mut to: &TcpStream) {
    if io::copy(&mut from, &mut to).is_ok() {
        let _ = to.shutdown(Shutdown::Write);
    } else {
        let _ = from.shutdown(Shutdown::Both);
        let _ = to.shutdown(Shutdown::Both);
    }
}

pub(crate) struct Viewer {
    host: SocketAddr,
    token: u32,
    tunnels: Tunnels,
    ready: bool,
}

impl Viewer {
    pub fn new(info: &SessionInfo) -> Self {
        Self { host: info.addr, token: info.token, tunnels: Tunnels::default(), ready: false }
    }

    pub fn dispatch(&mut self, ty: u8, body: &[u8], events: &Sender<Event>) {
        match (ty, body) {
            (T_ADB_START, [status]) => {
                self.ready = *status == 0;
                let msg = if self.ready {
                    format!("ADB 转发已开启，对方可用 adb -P {HOST_PORT} devices 查看设备")
                } else {
                    format!("ADB 转发失败，请检查被控端的 127.0.0.1:{HOST_PORT} 是否已被占用")
                };
                let _ = events.send(Event::Notice(msg));
            }
            (T_ADB_OPEN, request) if self.ready && request.len() == 32 => {
                let ticket: Ticket = request[..16].try_into().unwrap();
                let proof: Ticket = request[16..].try_into().unwrap();
                let Some(slot) = self.tunnels.reserve(ticket) else { return };
                let (host, token, events) = (self.host, self.token, events.clone());
                let _ = thread::Builder::new().name("adb-viewer".into()).spawn(move || {
                    let Ok(wire) = open(host, token, ticket, proof) else {
                        let _ = events.send(Event::Notice("ADB 转发连接失败，请检查与被控端的网络连接".into()));
                        return;
                    };
                    // Never accept a destination from the peer.
                    let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, SERVER_PORT));
                    match TcpStream::connect_timeout(&addr, CONNECT_TIMEOUT) {
                        Ok(local) => {
                            if let Err(e) = slot.bridge(local, wire) {
                                crate::crumb(&format!("ADB forwarding: {e}"));
                            }
                        }
                        Err(_) => {
                            let _ = events.send(Event::Notice("连不上本机 ADB，请在控制端运行 adb start-server 后重试".into()));
                        }
                    }
                });
            }
            _ => {}
        }
    }
}

fn open(host: SocketAddr, token: u32, ticket: Ticket, proof: Ticket) -> io::Result<TcpStream> {
    let mut wire = TcpStream::connect_timeout(&host, CONNECT_TIMEOUT)?;
    wire.set_nodelay(true)?;
    wire.set_write_timeout(Some(CONNECT_TIMEOUT))?;
    wire.set_read_timeout(Some(CONNECT_TIMEOUT))?;
    let mut hello = token.to_le_bytes().to_vec();
    hello.extend_from_slice(&ticket);
    write_msg(&mut wire, ADB_HELLO, &hello)?;
    let (ty, body) = read_msg(&mut wire)?;
    if ty != ADB_HELLO || body != proof {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "ADB handshake rejected"));
    }
    wire.set_write_timeout(None)?;
    wire.set_read_timeout(None)?;
    Ok(wire)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    #[test]
    fn pending_connections_are_bounded_and_tickets_unique() {
        let tunnels = Tunnels::default();
        let mut slots = Vec::new();
        for i in 0..MAX_CONNECTIONS {
            slots.push(tunnels.reserve([i as u8; 16]).unwrap());
            assert!(tunnels.reserve([i as u8; 16]).is_none());
        }
        assert!(tunnels.reserve([255; 16]).is_none());
        slots.pop();
        assert!(tunnels.reserve([255; 16]).is_some());
    }

    #[test]
    fn reject_a_data_connection_without_the_host_proof() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server = thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let (ty, body) = read_msg(&mut s).unwrap();
            assert_eq!(ty, ADB_HELLO);
            assert_eq!(body[4..], [1; 16]);
            write_msg(&mut s, ADB_HELLO, &[1; 16]).unwrap();
        });
        assert_eq!(open(addr, 42, [1; 16], [2; 16]).unwrap_err().kind(), io::ErrorKind::PermissionDenied);
        server.join().unwrap();
    }
}
