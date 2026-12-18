//! Reverse direction: a local adb client arrives here, but the viewer dials the data
//! connection back to our existing control port, so it needs no inbound firewall rule.

use crate::session::Session;
use std::collections::HashMap;
use std::io;
use std::net::{Ipv4Addr, TcpListener, TcpStream};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};
use uulan_core::adb::{Slot, Ticket, Tunnels, HOST_PORT};
use uulan_core::net::write_msg;
use uulan_core::proto::{ADB_HELLO, T_ADB_OPEN, T_ADB_START};

const WAIT: Duration = Duration::from_secs(8);

pub(crate) struct Forwarder {
    listener: TcpListener,
    pending: HashMap<Ticket, Pending>,
    tunnels: Tunnels,
}

pub(crate) struct Pending {
    accepted: Instant,
    local: TcpStream,
    proof: Ticket,
    slot: Slot,
}

impl Forwarder {
    pub fn start(session: &Arc<Session>) -> io::Result<Self> {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, HOST_PORT))?;
        listener.set_nonblocking(true)?;
        let weak = Arc::downgrade(session);
        thread::Builder::new().name("adb-listen".into()).spawn(move || {
            while let Some(session) = weak.upgrade() {
                let next = {
                    let mut guard = session.adb.lock().unwrap();
                    let Some(adb) = guard.as_mut() else { return };
                    adb.accept()
                };
                match next {
                    Ok(Some(request)) => {
                        if !session.link.send(T_ADB_OPEN, &request) {
                            return;
                        }
                    }
                    Ok(None) => thread::sleep(Duration::from_millis(20)),
                    Err(e) => {
                        crate::log(format!("ADB accept: {e}"));
                        thread::sleep(Duration::from_millis(250));
                    }
                }
            }
        })?;
        Ok(Self { listener, pending: HashMap::new(), tunnels: Tunnels::default() })
    }

    fn accept(&mut self) -> io::Result<Option<[u8; 32]>> {
        self.pending.retain(|_, p| p.accepted.elapsed() < WAIT);
        let local = match self.listener.accept() {
            Ok((local, _)) => local,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => return Ok(None),
            Err(e) => return Err(e),
        };
        local.set_nonblocking(false)?;
        let mut request = [0; 32];
        getrandom::fill(&mut request).map_err(|e| io::Error::other(e.to_string()))?;
        let ticket = request[..16].try_into().unwrap();
        let proof = request[16..].try_into().unwrap();
        let Some(slot) = self.tunnels.reserve(ticket) else { return Ok(None) };
        self.pending.insert(ticket, Pending { accepted: Instant::now(), local, proof, slot });
        Ok(Some(request))
    }

    pub fn take(&mut self, ticket: &Ticket) -> Option<Pending> {
        self.pending.remove(ticket).filter(|p| p.accepted.elapsed() < WAIT)
    }
}

impl Pending {
    pub fn connect(self, mut wire: TcpStream) -> io::Result<()> {
        wire.set_write_timeout(Some(Duration::from_secs(3)))?;
        write_msg(&mut wire, ADB_HELLO, &self.proof)?;
        wire.set_write_timeout(None)?;
        self.slot.bridge(self.local, wire)
    }
}

pub(crate) fn start(session: &Arc<Session>) {
    let mut guard = session.adb.lock().unwrap();
    if guard.is_some() || session.link.stopped() {
        return;
    }
    match Forwarder::start(session) {
        Ok(adb) => {
            *guard = Some(adb);
            // Send status before the listener thread can issue the first open request.
            session.link.send(T_ADB_START, &[0]);
            crate::log(format!("ADB forwarding on 127.0.0.1:{HOST_PORT}"));
        }
        Err(e) => {
            crate::log(format!("ADB forwarding unavailable: {e}"));
            session.link.send(T_ADB_START, &[1]);
        }
    }
}
